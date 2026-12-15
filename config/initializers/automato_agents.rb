# Automato fork: hooks the agents layer (automato_agents/) into Chatwoot's AsyncDispatcher.
# This must run before the to_prepare block in config/initializers/event_handlers.rb, which
# builds the Dispatcher and subscribes the listeners (BaseDispatcher#load_listeners).
# Initializers load in alphabetical order, so this block is registered first.
Rails.application.config.to_prepare do
  AsyncDispatcher.prepend(AutomatoAgents::AsyncDispatcherExtension)
end

# Automato fork: the agents layer safety net (AutomatoAgents::ReconcileJob). Registered here
# instead of config/schedule.yml to keep the upstream file untouched. Its own source tag keeps
# it out of the schedule.yml cleanup, and load_from_hash (without the bang) never destroys the
# jobs of other sources: load_from_hash! would remove every schedule.yml job not in this hash.
Rails.application.reloader.to_prepare do
  if Sidekiq.server?
    errors = Sidekiq::Cron::Job.load_from_hash(
      {
        'automato_agents_reconcile_job' => {
          'cron' => '*/2 * * * *',
          'class' => 'AutomatoAgents::ReconcileJob',
          'queue' => 'scheduled_jobs'
        }
      },
      source: 'automato_agents'
    )
    Sidekiq.logger.error("Invalid automato_agents cron entries: #{errors}") if errors.present?
  end
end
