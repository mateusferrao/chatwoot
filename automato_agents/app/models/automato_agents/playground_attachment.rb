# A file the Super Admin sent as the customer in a playground session. It answers what the media
# port (AutomatoAgents::Media::Converter and Media::Kind) reads of a core Attachment, so it is
# turned into text the same way, once, with the text kept in its meta. file_type takes the values
# of Attachment#file_type (image, audio, video, file), from the content type as the core does.
class AutomatoAgents::PlaygroundAttachment < ApplicationRecord
  extend FileTypeHelper

  belongs_to :message, class_name: 'AutomatoAgents::PlaygroundMessage', foreign_key: :playground_message_id, inverse_of: :attachments
  has_one_attached :file

  validates :file_type, :file, presence: true
  validate :file_within_account_limit

  # The attachment of an uploaded file (ActionDispatch::Http::UploadedFile).
  def self.from_upload(upload)
    new(file: upload, file_type: file_type(upload.content_type).to_s)
  end

  def message_id
    playground_message_id
  end

  # Core attachments store the extension of some channels; the media port falls back to the
  # file name.
  def extension
    nil
  end

  # Only read for locations, which the playground does not send.
  def fallback_title
    file.filename.to_s
  end

  private

  # A file the media port would not open (Media::Converter) is not stored either.
  def file_within_account_limit
    return unless file.attached?

    max_mb = AutomatoAgents::AccountSetting.for(message.playground_session.account).media_max_file_mb
    errors.add(:file, :too_large, max_mb: max_mb) if file.blob.byte_size > max_mb.megabytes
  end
end
