FactoryBot.define do
  factory :automato_agents_agent_version, class: 'AutomatoAgents::AgentVersion' do
    team { association :automato_agents_team }
    sequence(:display_name) { |n| "Agente #{n}" }
  end
end
