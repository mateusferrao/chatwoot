# Safety net of the agents layer, scheduled by sidekiq-cron (config/initializers/automato_agents.rb)
# on a queue of the main Sidekiq, so it also runs while the chatwoot-agents service is down:
# - a run left `running` (the worker was killed mid-turn, so its ensure never ran) is closed as failed;
# - a conversation pending on a team bot whose customer has waited too long without an answer (the
#   turn was lost: agents service down, job retries exhausted) goes to humans with the fallback
#   message, instead of waiting unseen.
class AutomatoAgents::ReconcileJob < ApplicationJob
  queue_as :scheduled_jobs

  # A turn takes up to ~170 s and holds its lock for 300 s (AutomatoAgents::TurnJob).
  ABANDONED_RUN_AFTER = 10.minutes
  # Longer than the longest debounce (60 s) plus the slowest turn (~170 s), so a live turn is
  # never preempted.
  STALLED_CONVERSATION_AFTER = 5.minutes

  def perform
    close_abandoned_runs
    hand_off_stalled_conversations
  end

  private

  def close_abandoned_runs
    AutomatoAgents::Run.where(status: 'running', started_at: ...ABANDONED_RUN_AFTER.ago).find_each do |run|
      run.update!(status: 'failed', finished_at: Time.current, error_class: 'Abandoned',
                  error_message: "still running after #{ABANDONED_RUN_AFTER.inspect}")
    end
  end

  # Every team with a bot, enabled or not: a conversation of a disabled team is handed off too.
  def hand_off_stalled_conversations
    AutomatoAgents::Team.where.not(agent_bot_id: nil).includes(:agent_bot).find_each do |team|
      team.pending_bot_conversations.find_each do |conversation|
        hand_off_if_stalled(conversation, team)
      rescue StandardError => e
        # one broken conversation must not keep the others waiting
        ChatwootExceptionTracker.new(e, account: conversation.account).capture_exception
      end
    end
  end

  def hand_off_if_stalled(conversation, team)
    unanswered = AutomatoAgents::Chatwoot::UnansweredMessages.of(conversation, team.agent_bot_id)
    return unless unanswered.exists?(created_at: ...STALLED_CONVERSATION_AFTER.ago)

    Rails.logger.warn("[AutomatoAgents] stalled conversation handed off conversation=#{conversation.id}")
    hand_off(conversation, team, unanswered.maximum(:id))
  end

  # The fallback carries the ReplyMarker, so its messages are not answered again if the
  # conversation is returned to the agent. As in the turn, the message goes first because a bot
  # message clears waiting_since; the handoff sets it again even when sending fails.
  def hand_off(conversation, team, last_unanswered_id)
    AutomatoAgents::Chatwoot::Replier.send_text(
      conversation: conversation,
      agent_bot: team.agent_bot,
      content: AutomatoAgents::AccountSetting.for(conversation.account).fallback_message,
      content_attributes: AutomatoAgents::Chatwoot::ReplyMarker.content_attributes(run_id: nil, answered_through: last_unanswered_id)
    )
  ensure
    conversation.reload.bot_handoff!
  end
end
