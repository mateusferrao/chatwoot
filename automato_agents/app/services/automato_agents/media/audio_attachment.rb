# RubyLLM derives the input_audio format from the last part of the content type, which is not
# what OpenRouter expects for some of them (audio/mp4 is "m4a"; a content type with parameters
# breaks it). The media port gives the format itself (AutomatoAgents::Media::Kind::AUDIO_FORMATS).
class AutomatoAgents::Media::AudioAttachment < RubyLLM::Attachment
  attr_reader :format

  def initialize(source, format:)
    super(source)
    @format = format
  end
end
