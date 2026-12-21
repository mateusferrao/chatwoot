require 'rails_helper'

RSpec.describe AutomatoAgents::HandoffRules do
  let(:default_message) { 'Certo! Vou te passar para uma pessoa da nossa equipe, que vai continuar o seu atendimento por aqui.' }

  describe 'defaults' do
    it 'gives the customer the default message in pt-BR whatever the locale (turns run in jobs with the app locale, en)' do
      I18n.with_locale(:en) do
        expect(described_class.new({}).message('human_request')).to eq(default_message)
      end
    end

    it 'hands off a request for a person, with the default message and no destination, when there are no rules' do
      [nil, {}].each do |data|
        rules = described_class.new(data)

        expect(rules.enabled_decision_rules).to eq(['human_request'])
        expect(rules.message('human_request')).to eq(default_message)
        expect(rules.destination('human_request')).to eq('type' => 'none')
        expect(rules.enabled?('outside_hours')).to be(false)
      end
    end

    it 'keeps the default request for a person when only other rules are saved' do
      rules = described_class.new('unknown_answer' => { 'enabled' => true, 'message' => 'Já te passo.' })

      expect(rules.enabled_decision_rules).to eq(%w[human_request unknown_answer])
    end

    it 'turns the request for a person off only when it is saved off' do
      rules = described_class.new('human_request' => { 'enabled' => false, 'message' => 'Oi' })

      expect(rules.enabled_decision_rules).to be_empty
    end

    it 'hands off on the first unknown answer and has no topics unless saved' do
      rules = described_class.new({})

      expect(rules.after).to eq(1)
      expect(rules.topics).to eq([])
      expect(rules.destination('unknown_answer')).to eq('type' => 'none')
    end
  end

  it 'reads the saved rules, in a fixed order' do
    rules = described_class.new(
      'sensitive_topics' => { 'enabled' => true, 'topics' => ['Cancelamento'], 'message' => 'Um especialista já te responde.',
                              'destination' => { 'type' => 'team', 'id' => 7 } },
      'unknown_answer' => { 'enabled' => true, 'after' => 3, 'message' => 'Vou chamar a equipe.' },
      'human_request' => { 'enabled' => true, 'message' => 'Te passo agora.', 'destination' => { 'type' => 'agent', 'id' => 4 } }
    )

    expect(rules.enabled_decision_rules).to eq(%w[human_request unknown_answer sensitive_topics])
    expect(rules.message('human_request')).to eq('Te passo agora.')
    expect(rules.destination('human_request')).to eq('type' => 'agent', 'id' => 4)
    expect(rules.destination('sensitive_topics')).to eq('type' => 'team', 'id' => 7)
    expect(rules.after).to eq(3)
    expect(rules.topics).to eq(['Cancelamento'])
  end
end
