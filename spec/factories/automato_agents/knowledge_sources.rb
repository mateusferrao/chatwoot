FactoryBot.define do
  factory :automato_agents_knowledge_source, class: 'AutomatoAgents::KnowledgeSource' do
    team factory: :automato_agents_team
    kind { 'faq' }
    sequence(:title) { |n| "Qual o horário de atendimento #{n}?" }
    answer { 'De segunda a sexta, das 9h às 18h.' }

    trait :file do
      kind { 'file' }
      answer { nil }
      transient do
        content { 'Tabela de preços' }
        filename { 'precos.txt' }
        content_type { 'text/plain' }
      end
      after(:build) do |source, evaluator|
        source.file.attach(io: StringIO.new(evaluator.content), filename: evaluator.filename, content_type: evaluator.content_type)
      end
    end
  end
end
