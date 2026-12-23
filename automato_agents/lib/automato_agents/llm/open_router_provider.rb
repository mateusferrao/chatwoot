# Builds RubyLLM contexts that talk to OpenRouter with the Automato key. The global RubyLLM
# configuration belongs to the core and is never touched.
class AutomatoAgents::Llm::OpenRouterProvider
  API_KEY_ENV = 'AUTOMATO_AGENTS_OPENROUTER_API_KEY'.freeze
  APP_NAME = 'Automato Agents'.freeze
  DEFAULT_APP_URL = 'https://automato.pro'.freeze
  PROVIDER = :openrouter

  # Turn time budget: TurnJob holds the conversation lock for 300 s and the lock is released
  # without an owner check, so a turn must finish well before it. RubyLLM sets Faraday's
  # timeout, which net_http applies to connecting and to each read (it also bounds writing the
  # request body), so one attempt takes at most timeout to connect + timeout waiting for a
  # response read.
  # - Chat calls (#context): with one retry after at most RETRY_MAX_INTERVAL,
  #   (20 + 20) x 2 + 5 = 85 s per call. A turn makes the answer call and, when the conversation
  #   summary is updated (Conversations::Summarizer), a summary call first: ~170 s in the worst case.
  # - Tool rounds (Agents::Execution): an agent with tools makes up to MAX_TOOL_ROUNDS (5) more
  #   answer calls, one after each response that calls a tool. Once TOOL_ROUNDS_DEADLINE (170 s)
  #   has passed since the run started, no tool call runs (whatever the tool name, an unknown one
  #   too) and no other tool round starts: Agents::RoundGuard raises from the chat hooks. So the
  #   last tool round starts before 170 s and ends by 170 + 85 = 255 s.
  # - Final answer: when the model still calls tools after the rounds, or the deadline stopped them,
  #   one more answer call where no tool may be called. It starts only before FINAL_ANSWER_DEADLINE
  #   (200 s; checked by Execution and again by the guard in the request hook), so it ends by
  #   200 + 85 = 285 s, 15 s under the lock, plus the milliseconds of the tools themselves and of
  #   recording the calls (database writes). Past 200 s the turn fails as before, which only sends
  #   the fallback message and hands off. The run starts right after the lock is taken, and the
  #   deadlines use the wall clock, like MEDIA_TIME_BUDGET. Without tools, nothing changes: one
  #   answer call. The fields of a form procedure are recorded within these rounds too; once its
  #   required fields are done, no other call starts (Agents::ProcedureCompletedSignal), not even the
  #   final answer, and the code completes the turn with database writes and the handoff message
  #   (milliseconds).
  # - Media calls (#media_context, AutomatoAgents::Media::Converter): no retry, (30 + 30) = 60 s
  #   per call. No conversion starts once Media::TurnInput::MEDIA_TIME_BUDGET (20 s) has passed,
  #   so the media of a turn take at most ~20 + 60 = 80 s, whatever the number of attachments,
  #   plus reading the files from storage (local disk in production; on S3 the aws-sdk read
  #   timeout adds up to 60 s for the one file being read).
  # - The knowledge search embeds the customer text first (#query_embedding_context,
  #   AutomatoAgents::Knowledge::Search): no retry, (5 + 5) = 10 s; on a failure the search falls
  #   back to full text and the turn goes on. Its two queries take well under a second (~0.4 s
  #   measured for a team of 2,000 chunks that almost all match).
  # Together, ~285 s in the very worst case, ~15 s under the lock: a turn that ends with the final
  # answer call. Without one, summary, media, search and the first answer call take up to
  # ~261 s (85 + 80 + 10 + 85), and a turn that ends with a tool round ends by ~255 s.
  # Caveats: on S3 (not production, which keeps files on local disk) a stalled read adds up to
  # 60 s and passes the lock; and the read timeout restarts on every chunk read, so a server that
  # keeps trickling bytes can outlast it.
  REQUEST_TIMEOUT = 20
  MAX_RETRIES = 1
  RETRY_MAX_INTERVAL = 5
  # A transcription or a PDF read answers in one longer response: a longer timeout, no retry.
  MEDIA_REQUEST_TIMEOUT = 30
  # Knowledge base ingestion (AutomatoAgents::Knowledge::IngestJob) runs outside any turn and
  # lock, in the one-thread knowledge capsule of the agents worker (AutomatoAgents::KnowledgeCapsule),
  # holding that thread while it waits.
  # - Reading a PDF of the base (up to 20 MB, OCR billed per page) answers once the whole file is
  #   read: a long timeout and no retry, so an OCR already billed is not paid twice.
  # - An embedding call (64 chunks at most) answers in a few seconds: one retry.
  KNOWLEDGE_PDF_REQUEST_TIMEOUT = 180
  EMBEDDING_REQUEST_TIMEOUT = 60
  # The embedding of the customer text, inside a turn: one short text answers in well under a
  # second, and a failure only drops the vector half of the search.
  QUERY_EMBEDDING_REQUEST_TIMEOUT = 5

  def initialize(account:)
    @account = account
  end

  def context
    build_context(request_timeout: REQUEST_TIMEOUT, max_retries: MAX_RETRIES)
  end

  # For the calls that turn media into text (AutomatoAgents::Media::Converter).
  def media_context
    build_context(request_timeout: MEDIA_REQUEST_TIMEOUT, max_retries: 0)
  end

  # For reading the PDFs of the knowledge base (AutomatoAgents::Knowledge::Extractor).
  def knowledge_pdf_context
    build_context(request_timeout: KNOWLEDGE_PDF_REQUEST_TIMEOUT, max_retries: 0)
  end

  # For the embeddings of the knowledge base (AutomatoAgents::Knowledge::Embedder).
  def embedding_context
    build_context(request_timeout: EMBEDDING_REQUEST_TIMEOUT, max_retries: MAX_RETRIES)
  end

  # For the embedding of the customer text a turn searches the knowledge base with
  # (AutomatoAgents::Knowledge::Search).
  def query_embedding_context
    build_context(request_timeout: QUERY_EMBEDDING_REQUEST_TIMEOUT, max_retries: 0)
  end

  private

  def build_context(request_timeout:, max_retries:)
    api_key = ENV.fetch(API_KEY_ENV, nil)
    if api_key.blank?
      Rails.logger.error("[AutomatoAgents] #{API_KEY_ENV} is not set; account=#{@account.id} cannot call OpenRouter")
      raise AutomatoAgents::Llm::MissingApiKeyError
    end

    RubyLLM.context do |config|
      configure_openrouter(config, api_key)
      config.request_timeout = request_timeout
      config.max_retries = max_retries
      config.retry_max_interval = RETRY_MAX_INTERVAL
    end
  end

  def configure_openrouter(config, api_key)
    config.openrouter_api_key = api_key
    config.openrouter_app_name = APP_NAME
    config.openrouter_app_url = ENV.fetch('FRONTEND_URL', nil).presence || DEFAULT_APP_URL
  end
end
