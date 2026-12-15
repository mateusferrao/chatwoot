# The customer messages of a conversation the team bot has not answered yet: incoming public
# messages after the last one a message of the bot answered (its ReplyMarker, written with the
# message) or after the last human reply. Automated messages (e.g. a greeting automation) do not
# answer the customer. Shared by the turn and by the reconciliation of stalled conversations.
class AutomatoAgents::Chatwoot::UnansweredMessages
  def self.of(conversation, agent_bot_id)
    messages = conversation.messages.incoming.where(private: false)
    answered_through = [
      AutomatoAgents::Chatwoot::ReplyMarker.last_answered_message_id(conversation, agent_bot_id),
      AutomatoAgents::Chatwoot::HumanReply.of(conversation.messages).maximum(:id)
    ].compact.max
    return messages if answered_through.nil?

    messages.where(id: (answered_through + 1)..)
  end
end
