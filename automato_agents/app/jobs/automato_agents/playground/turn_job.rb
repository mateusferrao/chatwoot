# Runs the turn of a playground session (AutomatoAgents::Playground::Turn) on the queue of the
# agents worker, like the conversation turns. The session lock keeps two jobs from answering the
# same messages: a job that finds it taken tries again later, and then finds nothing to answer if
# the other turn already did.
class AutomatoAgents::Playground::TurnJob < ApplicationJob
  queue_as :automato_agents

  # The playground turn does the same work as a conversation turn, minus the summary.
  LOCK_TIMEOUT = AutomatoAgents::TurnJob::LOCK_TIMEOUT
  LOCK_RETRY_DELAY = 5.seconds

  def perform(session_id)
    session = AutomatoAgents::PlaygroundSession.find_by(id: session_id)
    return if session.nil?

    performed = Redis::LockManager.new.with_lock(lock_key(session_id), LOCK_TIMEOUT) do
      AutomatoAgents::Playground::Turn.new(session).perform
    end
    self.class.set(wait: LOCK_RETRY_DELAY).perform_later(session_id) unless performed
  end

  private

  def lock_key(session_id)
    "AUTOMATO_AGENTS::PLAYGROUND_TURN_LOCK::#{session_id}"
  end
end
