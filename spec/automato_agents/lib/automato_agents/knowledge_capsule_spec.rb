require 'rails_helper'
require 'sidekiq/capsule'

RSpec.describe AutomatoAgents::KnowledgeCapsule do
  def sidekiq_config(queues)
    Sidekiq::Config.new.tap { |config| config.queues = queues }
  end

  it 'adds a capsule of one thread for the knowledge queue to the agents Sidekiq' do
    config = sidekiq_config(%w[automato_agents])

    described_class.register(config)

    capsule = config.capsules.fetch('automato_agents_knowledge')
    expect(capsule).to have_attributes(concurrency: 1, queues: %w[automato_agents_knowledge])
    expect(config.default_capsule.queues).to eq(%w[automato_agents])
  end

  it 'leaves the main Sidekiq, which never takes the knowledge queue, without it' do
    main_queues = YAML.safe_load(ERB.new(Rails.root.join('config/sidekiq.yml').read).result, permitted_classes: [Symbol])[:queues]
    config = sidekiq_config(main_queues)

    described_class.register(config)

    expect(config.capsules.keys).to eq(%w[default])
    expect(main_queues).not_to include('automato_agents_knowledge', 'automato_agents')
  end

  it 'takes the queue of the ingestion jobs' do
    expect([AutomatoAgents::Knowledge::IngestJob, AutomatoAgents::Knowledge::ReindexJob].map { |job| job.new.queue_name })
      .to all(eq(described_class::QUEUE))
  end
end
