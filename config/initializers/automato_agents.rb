# Automato fork: hooks the agents layer (automato_agents/) into Chatwoot's AsyncDispatcher.
# This must run before the to_prepare block in config/initializers/event_handlers.rb, which
# builds the Dispatcher and subscribes the listeners (BaseDispatcher#load_listeners).
# Initializers load in alphabetical order, so this block is registered first.
Rails.application.config.to_prepare do
  AsyncDispatcher.prepend(AutomatoAgents::AsyncDispatcherExtension)
end

# Automato fork: the knowledge base ingestion runs in a capsule of one thread of the agents worker
# only (AutomatoAgents::KnowledgeCapsule). After initialize, so the module autoloads; still before
# Sidekiq::CLI#run starts the capsules.
Rails.application.config.after_initialize do
  Sidekiq.configure_server { |config| AutomatoAgents::KnowledgeCapsule.register(config) }
end

# Automato fork: the agents layer safety net (AutomatoAgents::ReconcileJob). Registered here
# instead of config/schedule.yml to keep the upstream file untouched. sidekiq-cron 2.4 only
# knows the sources "schedule" and "dynamic" (Sidekiq::Cron::Job#initialize), so this job is
# "dynamic": the schedule.yml reload (load_from_hash! with source "schedule") only removes
# "schedule" jobs missing from that file and leaves it alone. load_from_hash, without the bang,
# never destroys other jobs (load_from_hash! would remove every "schedule" job not in this hash).
Rails.application.reloader.to_prepare do
  if Sidekiq.server?
    errors = Sidekiq::Cron::Job.load_from_hash(
      {
        'automato_agents_reconcile_job' => {
          'cron' => '*/2 * * * *',
          'class' => 'AutomatoAgents::ReconcileJob',
          'queue' => 'scheduled_jobs'
        }
      }
    )
    Sidekiq.logger.error("Invalid automato_agents cron entries: #{errors}") if errors.present?
  end
end
