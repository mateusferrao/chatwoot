FactoryBot.define do
  factory :automato_agents_playground_session, class: 'AutomatoAgents::PlaygroundSession' do
    team { association :automato_agents_team }
  end
end
