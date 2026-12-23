# The public messages of a conversation up to the ones a turn answers (not those), as the agent
# sees them. A reply of the bot sent after a customer message that arrived during its turn comes
# after that message, so it is kept although its id is greater than the first one answered.
# The latest ones (up to limit) go whole into the run's conversation_history: customer messages
# as user, the others as assistant, a human reply marked as such. The older ones that are not in
# the conversation summary yet are the ones to fold into it. Private notes and activity messages
# are left out. A customer message reads with the text its attachments got from the media port
# (AutomatoAgents::Media::MessageText.stored: only what is already kept, nothing is converted
# here), so an old audio shows as its transcription. In the history sent whole, a long attachment
# text (e.g. a PDF) keeps only its beginning: the turn that received it read it all, and every
# later turn would pay for it again; the summary gets it whole.
class AutomatoAgents::Chatwoot::ConversationHistory
  HUMAN_PREFIX = '[Atendente humano] '.freeze
  SPEAKER_LABELS = { customer: 'Cliente', agent: 'Agente', human: 'Atendente humano' }.freeze
  # Bounds the first summary of a long conversation the agent starts serving (e.g. a team
  # switched on in an inbox with old conversations): only its latest messages are summarized.
  MAX_MESSAGES_TO_SUMMARIZE = 200
  HISTORY_ATTACHMENT_CHARS = 2_000
  # The customer messages customer_contents reads, the latest ones.
  CUSTOMER_CONTENTS_LIMIT = 50

  # answering_ids: the customer messages the turn answers. summarized_through: the last message
  # already in the summary (nil when there is no summary).
  def initialize(conversation, answering_ids:, limit:, summarized_through:)
    @conversation = conversation
    @answering_ids = answering_ids
    @limit = limit
    @summarized_through = summarized_through
  end

  # The messages sent whole, oldest first.
  def recent_messages
    @recent_messages ||= previous_messages.reorder(id: :desc).limit(@limit).to_a.reverse
  end

  # The conversation_history of Agents::Runner#run.
  def entries
    speakers(recent_messages).map do |message, speaker|
      case speaker
      when :customer then { role: :user, content: text(message, max_attachment_chars: HISTORY_ATTACHMENT_CHARS) }
      when :human then { role: :assistant, content: "#{HUMAN_PREFIX}#{text(message)}" }
      else { role: :assistant, content: text(message) }
      end
    end
  end

  # The content of the latest CUSTOMER_CONTENTS_LIMIT public customer messages of the conversation,
  # also older than the history: what a value the agent writes must come from (Tools::CustomerText).
  # One query, by the (conversation_id, account_id, message_type, created_at) index.
  def customer_contents
    @conversation.messages.where(account_id: @conversation.account_id, message_type: :incoming, private: false)
                 .reorder(created_at: :desc).limit(CUSTOMER_CONTENTS_LIMIT).pluck(:content).compact
  end

  # The search text (Media::MessageText#search_text) of the latest customer message sent whole
  # that has any, nil without one: the context a short question is searched with.
  def last_customer_words
    recent_messages.reverse_each do |message|
      next unless message.incoming?

      text = AutomatoAgents::Media::MessageText.stored(message).search_text
      return text if text.present?
    end
    nil
  end

  # The older messages with text not summarized yet, oldest first.
  def messages_to_summarize
    @messages_to_summarize ||= begin
      older = previous_messages
      older = older.where(id: ...recent_messages.first.id) if recent_messages.any?
      older = older.where(id: (@summarized_through + 1)..) if @summarized_through
      older.reorder(id: :desc).limit(MAX_MESSAGES_TO_SUMMARIZE).to_a.reverse.select { |message| text(message).present? }
    end
  end

  # messages_to_summarize as one "Speaker: "text"" line each. The text is JSON-encoded, so a line
  # break (or a tag) a customer writes cannot fake a line of another speaker.
  def transcript_to_summarize
    speakers(messages_to_summarize).map { |message, speaker| "#{SPEAKER_LABELS.fetch(speaker)}: #{text(message).to_json}" }.join("\n")
  end

  private

  def previous_messages
    @conversation.messages.where(private: false, message_type: %i[incoming outgoing], id: ...@answering_ids.max)
                 .where.not(id: @answering_ids).includes(attachments: { file_attachment: :blob })
  end

  # A customer message with its attachments' kept text; blank when it has nothing readable
  # (e.g. an audio never transcribed). The others by their content.
  def text(message, max_attachment_chars: nil)
    return message.content.to_s unless message.incoming?

    message_text = AutomatoAgents::Media::MessageText.stored(message, max_attachment_chars: max_attachment_chars)
    message_text.readable? ? message_text.to_s : ''
  end

  # Pairs each message that has text with who wrote it.
  def speakers(messages)
    with_text = messages.select { |message| text(message).present? }
    human_ids = AutomatoAgents::Chatwoot::HumanReply.of(@conversation.messages.where(id: with_text.map(&:id))).pluck(:id).to_set
    with_text.map do |message|
      speaker = if message.incoming?
                  :customer
                else
                  human_ids.include?(message.id) ? :human : :agent
                end
      [message, speaker]
    end
  end
end
