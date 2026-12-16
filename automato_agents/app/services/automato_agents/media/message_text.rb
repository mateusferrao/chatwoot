# The text of a customer message as the agent reads it: its content, then each attachment as a
# label followed by its converted text in a delimited data block, or a note when the attachment
# has no text (not supported, too large, failed or beyond the turn limits).
class AutomatoAgents::Media::MessageText
  TAG = 'conteudo_do_anexo'.freeze
  # The text comes from the customer's file: its angle brackets are swapped for look-alikes, so
  # no nesting of the tag can close the block early.
  NEUTRAL_BRACKETS = ['<>', '‹›'].freeze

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

  def attachment_part(attachment)
    text = @attachment_texts[attachment.id]
    return AutomatoAgents::Media::Kind.unopened_note(attachment) if text.blank?

    "#{AutomatoAgents::Media::Kind.label(attachment)}\n<#{TAG}>\n#{text.tr(*NEUTRAL_BRACKETS)}\n</#{TAG}>"
  end
end
