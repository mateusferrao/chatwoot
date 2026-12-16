# The text of a customer message as the agent reads it: its content, then each attachment as a
# label followed by its converted text in a delimited data block, or a note when the attachment
# has no text (not supported, too large, failed or beyond the turn limits).
class AutomatoAgents::Media::MessageText
  TAG = 'conteudo_do_anexo'.freeze
  TAG_PATTERN = %r{<\s*/?\s*#{TAG}\s*>}i

  # With the texts already kept in the attachments' meta (history and summary: never converts).
  def self.stored(message)
    new(message, message.attachments.to_h { |attachment| [attachment.id, AutomatoAgents::Media::Kind.stored_text(attachment)] })
  end

  # attachment_texts: the text of each attachment of the message by id (nil: no text)
  def initialize(message, attachment_texts)
    @message = message
    @attachment_texts = attachment_texts
  end

  # Whether the message has something the agent can read: content or a converted attachment.
  def readable?
    @message.content.present? || attachments.any? { |attachment| @attachment_texts[attachment.id].present? }
  end

  def to_s
    [@message.content.presence, *attachments.map { |attachment| attachment_part(attachment) }].compact.join("\n")
  end

  private

  def attachments
    @message.attachments.sort_by(&:id)
  end

  # The text comes from the customer's file, so it must not close the block early.
  def attachment_part(attachment)
    text = @attachment_texts[attachment.id]
    return AutomatoAgents::Media::Kind.unopened_note(attachment) if text.blank?

    "#{AutomatoAgents::Media::Kind.label(attachment)}\n<#{TAG}>\n#{text.gsub(TAG_PATTERN, '')}\n</#{TAG}>"
  end
end
