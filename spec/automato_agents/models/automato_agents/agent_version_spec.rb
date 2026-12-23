require 'rails_helper'

RSpec.describe AutomatoAgents::AgentVersion do
  let(:team) { create(:automato_agents_team) }
  let(:super_admin) { create(:super_admin) }

  def create_version(**attributes)
    create(:automato_agents_agent_version, team: team, **attributes)
  end

  describe 'saving' do
    it 'numbers the versions sequentially per team' do
      other_team = create(:automato_agents_team, account: team.account)

      first = create_version
      second = create_version
      other = create(:automato_agents_agent_version, team: other_team)

      expect([first.number, second.number, other.number]).to eq([1, 2, 1])
    end

    it 'activates each new version on its team, with the team account' do
      first = create_version
      expect(team.reload.active_version).to eq(first)

      second = create_version(author: super_admin)

      expect(team.reload.active_version).to eq(second)
      expect(second).to have_attributes(account_id: team.account_id, author_id: super_admin.id)
      expect(first.reload).not_to be_active
      expect(second).to be_active
    end

    it 'activates the version even when the team would not pass its own validations now' do
      # e.g. an inbox of the team was linked to another bot after the team was saved
      create(:automato_agents_account_setting, account: team.account, enabled: true)
      team.update!(enabled: true)
      allow(team).to receive(:serving_conflicts).and_return(['Caixa: ligada a outro bot'])
      expect(team).not_to be_valid

      version = create_version

      expect(team.reload.active_version).to eq(version)
      expect(version.restore!(author: super_admin).reload).to be_active
    end

    it 'saves a draft with its number without activating it, and restoring the draft activates a copy' do
      active = create_version
      draft = create_version(draft: true, display_name: 'Rascunho')

      expect(draft.number).to eq(2)
      expect(team.reload.active_version).to eq(active)
      expect(draft).not_to be_active

      activated = draft.restore!(author: super_admin)

      expect(team.reload.active_version).to eq(activated)
      expect(activated).to have_attributes(number: 3, draft: false, display_name: 'Rascunho')
    end

    it 'neither numbers nor activates an invalid version' do
      version = build(:automato_agents_agent_version, team: team, display_name: '')

      expect(version.save).to be(false)
      expect(team.reload.active_version).to be_nil
      expect(described_class.count).to eq(0)
    end
  end

  describe 'immutability' do
    it 'cannot be changed nor destroyed once saved' do
      version = create_version(display_name: 'Ana')

      expect(version).to be_readonly
      expect { version.update!(display_name: 'Bia') }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { version.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect(described_class.find(version.id).display_name).to eq('Ana')
    end

    it 'leaves with its team when the team is destroyed' do
      create_version
      create_version

      team.destroy!

      expect(described_class.count).to eq(0)
    end
  end

  describe 'validations' do
    it 'requires the display name' do
      version = build(:automato_agents_agent_version, team: team, display_name: ' ')

      expect(version).not_to be_valid
      expect(version.errors[:display_name]).to be_present
    end

    it 'accepts a blank response limit or whole numbers from 50 to 4000' do
      [nil, 50, 4000].each do |limit|
        expect(build(:automato_agents_agent_version, team: team, max_response_chars: limit)).to be_valid
      end
    end

    it 'rejects response limits outside 50 to 4000 and non integers' do
      [49, 4001, 100.5, 'abc'].each do |limit|
        version = build(:automato_agents_agent_version, team: team, max_response_chars: limit)

        expect(version).not_to be_valid
        expect(version.errors[:max_response_chars]).to be_present
      end
    end

    it 'requires a team' do
      expect(build(:automato_agents_agent_version, team: nil)).not_to be_valid
    end
  end

  describe 'handoff rules' do
    let(:account) { team.account }
    let(:chatwoot_team) { create(:team, account: account) }
    let(:inbox) { create(:inbox, account: account) }
    let(:agent) { create(:user, account: account) }

    before do
      create(:automato_agents_team_inbox, team: team, inbox: inbox)
      create(:inbox_member, inbox: inbox, user: agent)
    end

    def version_with(rules)
      build(:automato_agents_agent_version, team: team, handoff_rules: rules)
    end

    def a_rule(**attributes)
      { 'enabled' => true, 'message' => 'Já te passo para a equipe.' }.merge(attributes.stringify_keys)
    end

    it 'saves without rules (an empty hash, the default)' do
      expect(create_version.handoff_rules).to eq({})
    end

    it 'saves every rule with its message, destination, count and topics' do
      rules = {
        'human_request' => a_rule(destination: { 'type' => 'agent', 'id' => agent.id }),
        'unknown_answer' => a_rule(after: 5, destination: { 'type' => 'team', 'id' => chatwoot_team.id }),
        'sensitive_topics' => a_rule(topics: ['Cancelamento', 'x' * 200], destination: { 'type' => 'none' }),
        'outside_hours' => a_rule
      }

      version = create_version(handoff_rules: rules)

      expect(version.reload.handoff_rules).to eq(rules)
      expect(version.handoff.enabled_decision_rules).to eq(%w[human_request unknown_answer sensitive_topics])
    end

    it 'rejects a shape out of the schema: unknown keys, wrong types, out of range counts, too long texts or too many topics' do
      invalid = [
        { 'transfer' => a_rule },
        { 'human_request' => a_rule(enabled: 'yes') },
        { 'human_request' => a_rule(extra: 1) },
        { 'human_request' => { 'message' => 'Sem enabled' } },
        { 'human_request' => a_rule(message: 'x' * 1001) },
        { 'human_request' => a_rule(destination: { 'type' => 'inbox', 'id' => 1 }) },
        { 'unknown_answer' => a_rule(after: 0) },
        { 'unknown_answer' => a_rule(after: 6) },
        { 'unknown_answer' => a_rule(after: '2') },
        { 'sensitive_topics' => a_rule(topics: ['x' * 201]) },
        { 'sensitive_topics' => a_rule(topics: Array.new(21) { |index| "Tema #{index}" }) },
        { 'outside_hours' => a_rule(destination: { 'type' => 'none' }) },
        []
      ]

      invalid.each do |rules|
        expect(version_with(rules)).not_to be_valid, "expected #{rules.inspect} to be invalid"
      end
    end

    it 'requires the message of a rule that is on, and the topics of the sensitive topics rule' do
      version = version_with(
        'human_request' => a_rule(message: '  '),
        'sensitive_topics' => a_rule(topics: []),
        'unknown_answer' => { 'enabled' => false }
      )

      expect(version).not_to be_valid
      expect(version.errors[:handoff_rules]).to contain_exactly(
        'needs the message of "Request for a person" while the rule is on',
        'needs at least one topic in "Sensitive topics" while the rule is on'
      )
    end

    it 'accepts as agents only those a handoff can assign: confirmed members of the team inboxes, or administrators' do
      administrator = create(:user, account: account, role: :administrator)
      outsider = create(:user, account: account)
      unconfirmed = create(:user, account: account, skip_confirmation: false)
      create(:inbox_member, inbox: inbox, user: unconfirmed)
      member_of_another_inbox = create(:user, account: account)
      create(:inbox_member, inbox: create(:inbox, account: account), user: member_of_another_inbox)

      [agent, administrator].each do |user|
        expect(version_with('human_request' => a_rule(destination: { 'type' => 'agent', 'id' => user.id }))).to be_valid
      end
      [outsider, unconfirmed, member_of_another_inbox].each do |user|
        version = version_with('human_request' => a_rule(destination: { 'type' => 'agent', 'id' => user.id }))
        expect(version).not_to be_valid
        expect(version.errors[:handoff_rules]).to eq(
          ['must send "Request for a person" to a confirmed agent of an inbox of the team, or an administrator of the account']
        )
      end
    end

    it 'requires destinations of the account of the version, even on rules that are off' do
      other_account = create(:account)
      version = version_with(
        'human_request' => a_rule(destination: { 'type' => 'team', 'id' => create(:team, account: other_account).id }),
        'unknown_answer' => { 'enabled' => false, 'destination' => { 'type' => 'agent', 'id' => create(:user, account: other_account).id } },
        'sensitive_topics' => a_rule(topics: ['Preço'], destination: { 'type' => 'team' })
      )

      expect(version).not_to be_valid
      expect(version.errors[:handoff_rules]).to contain_exactly(
        'must send "Request for a person" to a team of the account of the version',
        'must send "Unknown answer" to a confirmed agent of an inbox of the team, or an administrator of the account',
        'must send "Sensitive topics" to a team of the account of the version'
      )
    end
  end

  describe 'tools' do
    let(:account) { team.account }

    before do
      create(:label, account: account, title: 'acesso')
      create(:label, account: account, title: 'pagamento')
    end

    def version_with(tools)
      build(:automato_agents_agent_version, team: team, tools: tools)
    end

    def add_label(**attributes)
      { 'add_label' => { 'enabled' => true, 'labels' => %w[acesso pagamento] }.merge(attributes.stringify_keys) }
    end

    it 'saves without tools (an empty hash, the default): none is on' do
      version = create_version

      expect(version.tools).to eq({})
      expect(version.agent_tools.enabled_tools).to eq([])
    end

    it 'saves add_label with labels of the account' do
      version = create_version(tools: add_label)

      expect(version.reload.tools).to eq(add_label)
      expect(version.agent_tools.enabled_tools).to eq(['add_label'])
      expect(version.agent_tools.labels).to eq(%w[acesso pagamento])
    end

    it 'rejects labels that are not of the account of the version, on or off' do
      create(:label, title: 'outra')

      [add_label(labels: %w[acesso outra]), add_label(enabled: false, labels: %w[inexistente])].each do |tools|
        version = version_with(tools)

        expect(version).not_to be_valid
        expect(version.errors[:tools]).to eq(["have labels that are not of the account of the version: #{tools['add_label']['labels'].last}"])
      end
    end

    it 'requires a label while add_label is on' do
      version = version_with(add_label(labels: []))

      expect(version).not_to be_valid
      expect(version.errors[:tools]).to eq(['need at least one label in "Apply label" while it is on'])
      expect(version_with(add_label(enabled: false, labels: []))).to be_valid
    end

    it 'is not restored once one of its labels left the account' do
      version = create_version(tools: add_label)
      Label.find_by!(account: account, title: 'pagamento').destroy!

      expect { version.restore!(author: super_admin) }.to raise_error(ActiveRecord::RecordInvalid, /pagamento/)
    end

    it 'rejects a shape out of the schema: unknown tools or keys, wrong types, repeated, blank or too many labels' do
      many_labels = Array.new(AutomatoAgents::AgentTools::MAX_LABELS + 1) { |index| "etiqueta#{index}" }
      many_labels.each { |title| create(:label, account: account, title: title) }
      invalid = [
        { 'send_email' => { 'enabled' => true } },
        add_label(enabled: 'yes'),
        add_label(extra: 1),
        { 'add_label' => { 'labels' => ['acesso'] } },
        add_label(labels: 'acesso'),
        add_label(labels: %w[acesso acesso]),
        add_label(labels: ['']),
        add_label(labels: many_labels),
        []
      ]

      invalid.each do |tools|
        expect(version_with(tools)).not_to be_valid, "expected #{tools.inspect} to be invalid"
      end
    end

    describe 'the actions of 2.2' do
      before do
        create(:custom_attribute_definition, account: account, attribute_key: 'motivo', attribute_model: :conversation_attribute)
        create(:custom_attribute_definition, account: account, attribute_key: 'email_compra', attribute_model: :contact_attribute)
      end

      def set_attribute(conversation_attributes: ['motivo'], contact_attributes: ['email_compra'], enabled: true)
        lists = { 'conversation_attributes' => conversation_attributes, 'contact_attributes' => contact_attributes }
        { 'set_attribute' => { 'enabled' => enabled, **lists } }
      end

      let(:all_actions) do
        {
          'private_note' => { 'enabled' => true },
          **set_attribute,
          'update_contact' => { 'enabled' => true, 'fields' => %w[email name] },
          'set_priority' => { 'enabled' => true, 'priorities' => %w[high urgent] }
        }
      end

      it 'saves the actions with their lists' do
        version = create_version(tools: all_actions)

        tools = version.reload.agent_tools
        expect(tools.enabled_tools).to eq(%w[private_note set_attribute update_contact set_priority])
        expect(tools).to have_attributes(conversation_attributes: ['motivo'], contact_attributes: ['email_compra'],
                                         contact_fields: %w[email name], priorities: %w[high urgent])
      end

      it 'rejects attribute keys the account does not have with the model of their list, on or off' do
        create(:custom_attribute_definition, attribute_key: 'de_outra_conta', attribute_model: :conversation_attribute)

        version = version_with(set_attribute(conversation_attributes: %w[motivo email_compra de_outra_conta], contact_attributes: ['quantidade']))
        expect(version).not_to be_valid
        expect(version.errors[:tools]).to contain_exactly(
          'have conversation attributes that are not of the account of the version: email_compra, de_outra_conta',
          'have contact attributes that are not of the account of the version: quantidade'
        )

        version = version_with(set_attribute(enabled: false, conversation_attributes: ['apagado'], contact_attributes: []))
        expect(version).not_to be_valid
        expect(version.errors[:tools]).to eq(['have conversation attributes that are not of the account of the version: apagado'])
      end

      it 'rejects a key chosen both for the conversation and for the contact' do
        create(:custom_attribute_definition, account: account, attribute_key: 'motivo', attribute_model: :contact_attribute)

        version = version_with(set_attribute(contact_attributes: %w[motivo email_compra]))

        expect(version).not_to be_valid
        expect(version.errors[:tools]).to eq(['have attributes chosen both for the conversation and for the contact: motivo'])
      end

      it 'rejects contact fields and priorities out of their sets' do
        version = version_with(
          'update_contact' => { 'enabled' => true, 'fields' => %w[email phone_number] },
          'set_priority' => { 'enabled' => false, 'priorities' => %w[urgent critical] }
        )

        expect(version).not_to be_valid
        expect(version.errors[:tools]).to contain_exactly(
          'have contact fields the agent cannot update: phone_number', 'have invalid priorities: critical'
        )
      end

      it 'requires something in the list of an action while it is on' do
        version = version_with(
          **set_attribute(conversation_attributes: [], contact_attributes: []),
          'update_contact' => { 'enabled' => true, 'fields' => [] },
          'set_priority' => { 'enabled' => true, 'priorities' => [] }
        )

        expect(version).not_to be_valid
        expect(version.errors[:tools]).to contain_exactly(
          'need at least one attribute in "Set attribute" while it is on',
          'need at least one field in "Update contact" while it is on',
          'need at least one priority in "Set priority" while it is on'
        )
        off = { 'enabled' => false }
        expect(version_with('set_attribute' => off, 'update_contact' => off, 'set_priority' => off, 'private_note' => off)).to be_valid
      end

      it 'rejects a shape out of the schema' do
        invalid = [
          { 'private_note' => { 'enabled' => true, 'max' => 10 } },
          { 'private_note' => {} },
          set_attribute(conversation_attributes: 'motivo'),
          set_attribute(conversation_attributes: %w[motivo motivo]),
          set_attribute(contact_attributes: ['']),
          { 'update_contact' => { 'enabled' => true, 'fields' => %w[email name email] } },
          { 'update_contact' => { 'enabled' => true, 'fields' => [1] } },
          { 'set_priority' => { 'enabled' => true, 'priorities' => %w[low medium high urgent low] } },
          { 'set_priority' => [{ 'enabled' => true }] }
        ]

        invalid.each do |tools|
          expect(version_with(tools)).not_to be_valid, "expected #{tools.inspect} to be invalid"
        end
      end

      it 'is not restored once one of its attributes left the account' do
        version = create_version(tools: all_actions)
        CustomAttributeDefinition.find_by!(account: account, attribute_key: 'email_compra').destroy!

        expect { version.restore!(author: super_admin) }.to raise_error(ActiveRecord::RecordInvalid, /email_compra/)
      end
    end
  end

  describe '#restore!' do
    it 'creates a new active version with the content of the restored one and a note' do
      rules = { 'human_request' => { 'enabled' => false }, 'unknown_answer' => { 'enabled' => true, 'after' => 2, 'message' => 'Já volto.' } }
      create(:label, account: team.account, title: 'acesso')
      tools = { 'add_label' => { 'enabled' => true, 'labels' => ['acesso'] } }
      old = create_version(display_name: 'Ana', persona: 'Recepcionista', tone: 'Formal', instructions: 'Agende consultas',
                           greeting: 'Olá!', max_response_chars: 300, model: 'openai/gpt-5-mini', note: 'Primeira', handoff_rules: rules,
                           tools: tools)
      create_version(display_name: 'Bia')

      restored = old.restore!(author: super_admin)

      expect(restored).to have_attributes(
        number: 3, display_name: 'Ana', persona: 'Recepcionista', tone: 'Formal', instructions: 'Agende consultas',
        greeting: 'Olá!', max_response_chars: 300, model: 'openai/gpt-5-mini', author_id: super_admin.id,
        note: 'Restored from version 1', handoff_rules: rules, tools: tools
      )
      expect(team.reload.active_version).to eq(restored)
      expect(described_class.where(team: team).order(:number).pluck(:display_name)).to eq(%w[Ana Bia Ana])
    end
  end

  describe 'the team active version' do
    it 'must be a version of the team' do
      other_version = create(:automato_agents_agent_version, team: create(:automato_agents_team, account: team.account))

      team.active_version = other_version

      expect(team).not_to be_valid
      expect(team.errors[:active_version]).to be_present
    end
  end
end
