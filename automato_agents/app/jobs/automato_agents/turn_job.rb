class AutomatoAgents::TurnJob < ApplicationJob
  queue_as :automato_agents

  # A turn converts the attachments it answers (media calls, bounded by Media::TurnInput), searches
  # the knowledge base (one embedding call and two queries) and makes its chat calls (the
  # conversation summary, the answer and, for an agent with tools, the tool rounds and the final
  # answer bounded by Agents::Execution), all budgeted in AutomatoAgents::Llm::OpenRouterProvider
  # (~285 s in the very worst case, with files on local disk). The lock outlives it: an expired
  # lock would let the next turn answer the same messages again.
  LOCK_TIMEOUT = 300
  LOCK_RETRY_DELAY = 5.seconds

  def perform(conversation_id, token)
    # a newer message replaced the token and enqueued its own job, or this turn already ran
    return unless AutomatoAgents::TurnScheduler.current_token(conversation_id) == token

    conversation = Conversation.find_by(id: conversation_id)
    return if conversation.nil?

    performed = Redis::LockManager.new.with_lock(lock_key(conversation_id), LOCK_TIMEOUT) do
      run_turn(conversation, token)
    end
    self.class.set(wait: LOCK_RETRY_DELAY).perform_later(conversation_id, token) unless performed
  end

  private

  def run_turn(conversation, token)
    # a duplicate delivery of this job may have run the turn and consumed the token between
    # the check in #perform and taking the lock
    return unless AutomatoAgents::TurnScheduler.current_token(conversation.id) == token

    # a human may have taken over, or the team been disabled, since the turn was scheduled
    return unless AutomatoAgents::Team.for_inbox(conversation.inbox)&.serves?(conversation)

    AutomatoAgents::Turn.new(conversation).perform
    # consume only our own token so a retry of this job does not repeat the turn, while a
    # token written by a newer message during the turn keeps its job alive
    Redis::Alfred.delete_if_equals(AutomatoAgents::TurnScheduler.token_key(conversation.id), token)
  end

  def lock_key(conversation_id)
    "AUTOMATO_AGENTS::TURN_LOCK::#{conversation_id}"
  end
end
