# The text of a knowledge source, before it is split into chunks:
# - FAQ: "Pergunta: <title>\nResposta: <answer>";
# - TXT/CSV: read directly (Media::PlainText);
# - DOCX/XLSX: read by our own code (Media::DocxText, Media::XlsxText), within the limits of
#   Media::OfficePackage;
# - PDF: read by the OpenRouter file-parser plugin with the account knowledge_pdf_engine (OCR).
#   The text comes whole in the file annotation of the response, not in the model answer, so the
#   answer is capped at a few tokens; the call goes to the ledger (kind ocr), with the team. The
#   OCR markdown loses its page markers ("1/7", "6 / 7": lines of a page sequence) and image
#   references ("![img-0.jpeg](img-0.jpeg)"), which only add noise to the chunks.
# Text past MAX_SOURCE_CHARS is cut, and the cut is logged.
class AutomatoAgents::Knowledge::Extractor
  MAX_SOURCE_CHARS = 1_000_000
  # The model answer is not used (the text comes in the annotation): the fewest tokens OpenAI-like
  # APIs accept.
  PDF_MAX_OUTPUT_TOKENS = 16
  PDF_PROMPT = 'Responda apenas: ok.'.freeze
  # The parser wraps the text of each file in <file name="...">...</file>.
  FILE_WRAPPER = %r{\A\s*<file(?:\s[^>]*)?>\s*|\s*</file>\s*\z}
  # A line with only "<page>/<pages>" (as the OCR writes the page footer), and a markdown image.
  PAGE_MARKER_LINE = %r{^[ \t]*(\d{1,4})[ \t]*/[ \t]*(\d{1,4})[ \t]*$\n?}
  # A "<page>/<pages>" line is a marker only when the same total is on this many such lines.
  MIN_PAGE_MARKERS = 2
  IMAGE_REFERENCE = /!\[[^\]\n]*\]\([^)\n]*\)/

  class EmptyTextError < StandardError
  end

  def initialize(source, llm_context: nil)
    @source = source
    @llm_context = llm_context
  end

  def text
    text = @source.faq? ? faq_text : file_text
    raise EmptyTextError, "the #{@source.faq? ? 'FAQ' : @source.file_kind} source has no text" if text.blank?

    cap(text.strip)
  end

  private

  def faq_text
    "Pergunta: #{@source.title.strip}\nResposta: #{@source.answer.to_s.strip}"
  end

  # One character over the limit is read, so a cut can be told apart from a text of exactly the limit.
  def file_text
    blob = @source.file.blob
    case @source.file_kind
    when :text then AutomatoAgents::Media::PlainText.read(blob, max_chars: MAX_SOURCE_CHARS + 1)
    when :docx then office_text(blob, AutomatoAgents::Media::DocxText)
    when :xlsx then office_text(blob, AutomatoAgents::Media::XlsxText)
    when :pdf then pdf_text(blob)
    else raise EmptyTextError, "unsupported file #{@source.file.content_type}"
    end
  end

  def office_text(blob, reader)
    blob.open do |file|
      reader.new(AutomatoAgents::Media::OfficePackage.new(file), max_chars: MAX_SOURCE_CHARS + 1).text
    end
  end

  def pdf_text(blob)
    setting = AutomatoAgents::AccountSetting.for(@source.account)
    response = pdf_chat(setting).ask(PDF_PROMPT, with: blob)
    # paid even when it brings no text
    AutomatoAgents::Usage::Recorder.record!(account: @source.account, model: setting.media_model, message: response, kind: 'ocr',
                                            team: @source.team)
    text = without_ocr_noise(annotation_text(response))
    raise EmptyTextError, "the PDF reader (#{setting.knowledge_pdf_engine}) returned no text" if text.blank?

    text
  end

  # A marker is a line of a page sequence: its total is on at least MIN_PAGE_MARKERS such lines and
  # its page is not past it. A lone "09/12" (a date) or "1/2" (a dose) stays. Lines left blank
  # collapse into one paragraph break.
  def without_ocr_noise(text)
    text = text.gsub(/\r\n?/, "\n").gsub(IMAGE_REFERENCE, '')
    totals = text.scan(PAGE_MARKER_LINE).map { |_page, total| total.to_i }.tally
    text = text.gsub(PAGE_MARKER_LINE) do |line|
      page, total = Regexp.last_match.captures.map(&:to_i)
      totals[total] >= MIN_PAGE_MARKERS && page <= total ? '' : line
    end
    text.gsub(/\n[ \t]*\n(?:[ \t]*\n)+/, "\n\n")
  end

  def pdf_chat(setting)
    llm_context.chat(model: setting.media_model, provider: AutomatoAgents::Llm::OpenRouterProvider::PROVIDER, assume_model_exists: true)
               .with_max_output_tokens(PDF_MAX_OUTPUT_TOKENS)
               .with_provider_options(plugins: [{ id: AutomatoAgents::Media::Converter::PDF_PLUGIN_ID,
                                                  pdf: { engine: setting.knowledge_pdf_engine } }])
  end

  # The text parts of the file annotations (choices[0].message.annotations[].file.content[]).
  def annotation_text(response)
    annotations = response.raw&.body&.dig('choices', 0, 'message', 'annotations')
    parts = Array(annotations).select { |annotation| annotation['type'] == 'file' }
                              .flat_map { |annotation| Array(annotation.dig('file', 'content')) }
    parts.select { |part| part['type'] == 'text' }.map { |part| part['text'].to_s.gsub(FILE_WRAPPER, '') }.join("\n\n")
  end

  def llm_context
    @llm_context ||= AutomatoAgents::Llm::OpenRouterProvider.new(account: @source.account).knowledge_pdf_context
  end

  def cap(text)
    return text if text.length <= MAX_SOURCE_CHARS

    Rails.logger.warn("[AutomatoAgents] knowledge source=#{@source.id} text cut at #{MAX_SOURCE_CHARS} characters")
    text.first(MAX_SOURCE_CHARS)
  end
end
