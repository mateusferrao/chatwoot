# The Sidekiq capsule that runs the knowledge base ingestion (AutomatoAgents::Knowledge::IngestJob
# and ReindexJob): their own queue, one thread, only in the agents worker (chatwoot-agents, run as
# `sidekiq -q automato_agents ...`). So an ingestion never takes a thread of the conversation turns
# (automato_agents) nor of the main Sidekiq (every inbound WhatsApp message, every reply), and only
# one runs at a time, whatever the number of sources queued. config/sidekiq.yml does not list the
# queue, so the main Sidekiq never takes it.
#
# Registered by config/initializers/automato_agents.rb. The worker is told apart by its queues:
# Sidekiq::CLI#parse sets the -q queues on the default capsule before CLI#run boots Rails, so they
# are known when the configure_server blocks run.
#
# Database pool: config/database.yml sizes it with SIDEKIQ_CONCURRENCY (default 10) in Sidekiq
# processes, which must cover the -c threads plus this one (4 for -c 3).
module AutomatoAgents::KnowledgeCapsule
  NAME = 'automato_agents_knowledge'.freeze
  QUEUE = 'automato_agents_knowledge'.freeze
  AGENTS_QUEUE = 'automato_agents'.freeze
  CONCURRENCY = 1

  def self.register(config)
    return unless config.queues.include?(AGENTS_QUEUE)

    config.capsule(NAME) do |capsule|
      capsule.concurrency = CONCURRENCY
      capsule.queues = [QUEUE]
    end
  end
end
