# The text of a customer message as the agent reads it: its content, then each attachment as a
# label followed by its converted text in a delimited data block, or a note when the attachment
# has no text (not supported, too large, failed or beyond the turn limits). For the knowledge base
# search, #words gives what the customer said and #material the text of what they sent.
class AutomatoAgents::Media::MessageText
  TAG = 'conteudo_do_anexo'.freeze
  # The text comes from the customer's file: its angle brackets are swapped for look-alikes, so
  # no nesting of the tag can close the block early.
  NEUTRAL_BRACKETS = ['<>', '‹›'].freeze

  TRUNCATED_NOTE = '[… o restante foi omitido]'.freeze
  # The attachment kinds whose text is something the customer sent, not said (see #material).
  MATERIAL_KINDS = [:image, :pdf, :docx, :xlsx, :text, :location].freeze

  # With the texts already kept in the attachments' meta (history and summary: never converts).
  # max_attachment_chars: keeps only the beginning of each attachment text (nil: whole).
  def self.stored(message, max_attachment_chars: nil)
    texts = message.attachments.to_h { |attachment| [attachment.id, AutomatoAgents::Media::Kind.stored_text(attachment)] }
    new(message, texts, max_attachment_chars: max_attachment_chars)
  end

  # attachment_texts: the text of each attachment of the message by id (nil: no text)
  def initialize(message, attachment_texts, max_attachment_chars: nil)
    @message = message
    @attachment_texts = attachment_texts
    @max_attachment_chars = max_attachment_chars
  end

  # Whether the message has something the agent can read: content or a converted attachment.
  def readable?
    @message.content.present? || attachments.any? { |attachment| @attachment_texts[attachment.id].present? }
  end

  def to_s
    [@message.content.presence, *attachments.map { |attachment| attachment_part(attachment) }].compact.join("\n")
  end

  # What the customer said, without labels, data tags or notes: the transcription of each audio and
  # then the content (an attachment caption, often the question), which goes last so it survives
  # when the search keeps only the end of a long query.
  def words
    [*attachment_texts(:audio), @message.content].compact_blank.join("\n")
  end

  # The text of what the customer sent rather than said: documents, images and locations. A sticker
  # is left out: it is a reaction, and its text describes a picture, not what the customer asks.
  def material
    attachment_texts(*MATERIAL_KINDS).compact_blank.join("\n")
  end

  # All the message gives the search, material first: the context of a short follow-up.
  def search_text
    [material, words].compact_blank.join("\n")
  end

  private

  def attachments
    @message.attachments.sort_by(&:id)
  end

  def attachment_texts(*kinds)
    attachments.select { |attachment| kinds.include?(AutomatoAgents::Media::Kind.of(attachment)) }
               .map { |attachment| @attachment_texts[attachment.id] }
  end

  def attachment_part(attachment)
    text = @attachment_texts[attachment.id]
    return AutomatoAgents::Media::Kind.unopened_note(attachment) if text.blank?

    "#{AutomatoAgents::Media::Kind.label(attachment)}\n<#{TAG}>\n#{shortened(text).tr(*NEUTRAL_BRACKETS)}\n</#{TAG}>"
  end

  def shortened(text)
    return text if @max_attachment_chars.nil? || text.length <= @max_attachment_chars

    "#{text.first(@max_attachment_chars)}\n#{TRUNCATED_NOTE}"
  end
end
