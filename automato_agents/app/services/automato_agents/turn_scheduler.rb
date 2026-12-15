# Debounces the turns of a conversation: every new message stores a fresh token and
# enqueues a TurnJob delayed by the account debounce (AccountSetting#debounce_seconds); only
# the job carrying the latest token runs the turn.
class AutomatoAgents::TurnScheduler
  # longer than the longest debounce (60 s), so the token outlives its job
  TOKEN_TTL = 600

  def self.schedule(conversation)
    token = SecureRandom.uuid
    Redis::Alfred.setex(token_key(conversation.id), token, TOKEN_TTL)
    AutomatoAgents::TurnJob.set(wait: debounce_delay(conversation)).perform_later(conversation.id, token)
  end

  def self.current_token(conversation_id)
    Redis::Alfred.get(token_key(conversation_id))
  end

  def self.token_key(conversation_id)
    "AUTOMATO_AGENTS::TURN_TOKEN::#{conversation_id}"
  end

  # Read by the account id, so the account itself is not loaded: a single query per message.
  # An account without a setting gets the column default.
  def self.debounce_delay(conversation)
    AutomatoAgents::AccountSetting.find_or_initialize_by(account_id: conversation.account_id).debounce_seconds.seconds
  end
end
