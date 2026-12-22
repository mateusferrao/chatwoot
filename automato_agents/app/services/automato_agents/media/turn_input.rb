# The input of a turn: the customer messages it answers as the agent reads them
# (AutomatoAgents::Media::MessageText), with their attachments turned into text by the media
# port (AutomatoAgents::Media::Converter). The conversions are bounded, so a burst of attachments
# cannot outlast the turn lock (see the time budget in AutomatoAgents::Llm::OpenRouterProvider):
# at most MAX_ATTACHMENTS_PER_TURN attachments, and none started after MEDIA_TIME_BUDGET seconds.
# The others reach the agent as attachments it cannot open.
class AutomatoAgents::Media::TurnInput
  MAX_ATTACHMENTS_PER_TURN = 5
  MEDIA_TIME_BUDGET = 20

  # text: what the agent reads. words and material: what the customer said and the text of what they
  # sent (MessageText#words and #material), which the knowledge base is searched with; all from the
  # same conversions.
  Input = Struct.new(:text, :words, :material)

  def initialize(run:, setting:)
    @run = run
    @setting = setting
  end

  # The text is blank when no message has text or a converted attachment. Attachments without text
  # still show in it as notes, so the agent knows the customer sent them.
  def read(messages)
    texts = message_texts(messages)
    return Input.new('', '', '') unless texts.any?(&:readable?)

    Input.new(*[:to_s, :words, :material].map { |part| texts.map(&part).compact_blank.join("\n") })
  end

  private

  def message_texts(messages)
    attachment_texts = convert(messages.flat_map { |message| message.attachments.sort_by(&:id) })
    messages.map { |message| AutomatoAgents::Media::MessageText.new(message, attachment_texts) }
  end

  # The text of each attachment by id, nil for those left unconverted by the limits.
  def convert(attachments)
    return {} if attachments.empty?

    converter = AutomatoAgents::Media::Converter.new(run: @run, setting: @setting)
    started_at = Time.current
    attachments.each_with_index.to_h do |attachment, index|
      within_limits = index < MAX_ATTACHMENTS_PER_TURN && Time.current - started_at < MEDIA_TIME_BUDGET
      [attachment.id, (converter.convert(attachment) if within_limits)]
    end
  end
end
