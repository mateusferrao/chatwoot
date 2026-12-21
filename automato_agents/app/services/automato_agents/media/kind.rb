# What the media port (AutomatoAgents::Media::Converter) makes of an attachment: its kind
# (:audio, :image, :sticker, :pdf, :docx, :xlsx, :text or :location; nil when it is not supported), where its
# text is kept in Attachment#meta, and how the agent sees it. Stickers are WhatsApp's image/webp
# images. Video, shared contacts, legacy office files (.doc, .xls) and other files are not supported.
class AutomatoAgents::Media::Kind
  # The input_audio formats OpenRouter accepts, by content type.
  AUDIO_FORMATS = {
    'audio/ogg' => 'ogg', 'audio/opus' => 'ogg',
    'audio/mpeg' => 'mp3', 'audio/mp3' => 'mp3',
    'audio/wav' => 'wav', 'audio/x-wav' => 'wav', 'audio/wave' => 'wav',
    'audio/mp4' => 'm4a', 'audio/x-m4a' => 'm4a', 'audio/m4a' => 'm4a',
    'audio/aac' => 'aac', 'audio/x-aac' => 'aac',
    'audio/flac' => 'flac'
  }.freeze
  IMAGE_CONTENT_TYPES = %w[image/jpeg image/png].freeze
  STICKER_CONTENT_TYPE = 'image/webp'.freeze
  PDF_CONTENT_TYPE = 'application/pdf'.freeze
  TEXT_CONTENT_TYPES = %w[text/plain text/csv].freeze
  TEXT_EXTENSIONS = %w[txt csv].freeze
  # Office files by content type, or by extension when sent as a generic zip or binary file (a
  # renamed .doc keeps its own content type and stays unsupported).
  OFFICE_CONTENT_TYPES = {
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document' => :docx,
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' => :xlsx
  }.freeze
  OFFICE_EXTENSIONS = { 'docx' => :docx, 'xlsx' => :xlsx }.freeze
  GENERIC_CONTENT_TYPES = %w[application/zip application/x-zip-compressed application/octet-stream].freeze

  # The core already shows transcribed_text under the audio in the dashboard.
  AUDIO_META_KEY = 'transcribed_text'.freeze
  META_KEY = 'automato_agents_text'.freeze

  LABELS = {
    audio: '[Áudio do cliente, transcrito]',
    image: '[Imagem enviada pelo cliente]',
    sticker: '[Figurinha enviada pelo cliente]',
    pdf: '[PDF enviado pelo cliente]',
    docx: '[Documento do Word enviado pelo cliente]',
    xlsx: '[Planilha do Excel enviada pelo cliente]',
    text: '[Arquivo de texto enviado pelo cliente]',
    location: '[Localização enviada]'
  }.freeze
  NOUNS = {
    'audio' => 'um áudio', 'image' => 'uma imagem', 'video' => 'um vídeo', 'file' => 'um arquivo',
    'location' => 'uma localização', 'contact' => 'um contato'
  }.freeze
  DEFAULT_NOUN = 'um anexo'.freeze
  STICKER_NOUN = 'uma figurinha'.freeze

  def self.of(attachment)
    case attachment.file_type
    when 'location' then :location
    when 'audio' then :audio if AUDIO_FORMATS.key?(content_type(attachment))
    when 'image' then image_kind(attachment)
    when 'file' then file_kind(attachment)
    end
  end

  # The content type without parameters (e.g. "audio/ogg; codecs=opus"), nil without a file.
  def self.content_type(attachment)
    return unless attachment.file.attached?

    attachment.file.content_type.to_s.split(';').first.to_s.strip.downcase.presence
  end

  def self.audio_format(attachment)
    AUDIO_FORMATS.fetch(content_type(attachment))
  end

  def self.meta_key(kind)
    kind == :audio ? AUDIO_META_KEY : META_KEY
  end

  # The text converted before, read only (nil when there is none).
  def self.stored_text(attachment)
    kind = of(attachment)
    return if kind.nil?

    attachment.meta&.dig(meta_key(kind)).presence
  end

  def self.label(attachment)
    LABELS.fetch(of(attachment))
  end

  # What the agent sees of an attachment without text (not supported, too large or failed).
  def self.unopened_note(attachment)
    noun = content_type(attachment) == STICKER_CONTENT_TYPE ? STICKER_NOUN : NOUNS.fetch(attachment.file_type, DEFAULT_NOUN)
    "[O cliente enviou #{noun} que não consigo abrir]"
  end

  def self.image_kind(attachment)
    content_type = content_type(attachment)
    return :sticker if content_type == STICKER_CONTENT_TYPE

    :image if IMAGE_CONTENT_TYPES.include?(content_type)
  end
  private_class_method :image_kind

  def self.file_kind(attachment)
    content_type = content_type(attachment)
    return if content_type.nil?

    document_kind(content_type, extension(attachment))
  end
  private_class_method :file_kind

  # The kind of a document file (:pdf, :docx, :xlsx or :text; nil when it is not supported) by
  # its content type (without parameters, downcased) and file extension (without the dot,
  # downcased). Also used by the knowledge base (AutomatoAgents::KnowledgeSource).
  def self.document_kind(content_type, extension)
    return :pdf if content_type == PDF_CONTENT_TYPE

    office_kind = office_kind(content_type, extension)
    return office_kind if office_kind

    :text if TEXT_CONTENT_TYPES.include?(content_type) || TEXT_EXTENSIONS.include?(extension)
  end

  def self.office_kind(content_type, extension)
    return OFFICE_CONTENT_TYPES[content_type] if OFFICE_CONTENT_TYPES.key?(content_type)

    OFFICE_EXTENSIONS[extension] if GENERIC_CONTENT_TYPES.include?(content_type)
  end
  private_class_method :office_kind

  def self.extension(attachment)
    (attachment.extension.presence || File.extname(attachment.file.filename.to_s).delete_prefix('.')).to_s.downcase
  end
  private_class_method :extension
end
