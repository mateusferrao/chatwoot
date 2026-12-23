# The messages of a playground session before the ones a turn answers, as the agent sees them: the
# conversation_history of the run (customer messages as user, agent messages as assistant) and the
# customer words the knowledge base search takes as context, in the same shape as the conversation
# turn (AutomatoAgents::Chatwoot::ConversationHistory). Only the latest `limit` messages: the
# playground has no summary, so the older ones are left out.
class AutomatoAgents::Playground::History
  # answering: the customer messages the turn answers.
  def initialize(session, answering:, limit:)
    @session = session
    @answering_ids = answering.map(&:id)
    @limit = limit
  end

  def entries
    recent_messages.filter_map do |message|
      if message.customer?
        text = customer_text(message)
        { role: :user, content: text } if text.present?
      elsif message.content.present?
        { role: :assistant, content: message.content }
      end
    end
  end

  # The content of the latest customer messages of the session, also older than the history
  # (Tools::CustomerText), in one query.
  def customer_contents
    @session.messages.where(role: 'customer').reorder(id: :desc)
            .limit(AutomatoAgents::Chatwoot::ConversationHistory::CUSTOMER_CONTENTS_LIMIT).pluck(:content).compact
  end

  # The search text (Media::MessageText#search_text) of the latest customer message that has
  # any, nil without one: the context a short question is searched with.
  def last_customer_words
    recent_messages.reverse_each do |message|
      next unless message.customer?

      text = AutomatoAgents::Media::MessageText.stored(message).search_text
      return text if text.present?
    end
    nil
  end

  private

  # An agent reply written after a customer message that arrived during its turn comes after that
  # message, so it is kept although its id is greater than the first one answered.
  def recent_messages
    @recent_messages ||= @session.messages.where(id: ...@answering_ids.max).where.not(id: @answering_ids)
                                 .includes(attachments: { file_attachment: :blob })
                                 .reorder(id: :desc).limit(@limit).to_a.reverse
  end

  # With the text its attachments already got from the media port, a long one shortened as in the
  # conversation history.
  def customer_text(message)
    message_text = AutomatoAgents::Media::MessageText.stored(
      message, max_attachment_chars: AutomatoAgents::Chatwoot::ConversationHistory::HISTORY_ATTACHMENT_CHARS
    )
    message_text.readable? ? message_text.to_s : ''
  end
end
