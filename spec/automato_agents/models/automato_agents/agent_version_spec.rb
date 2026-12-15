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

  describe '#restore!' do
    it 'creates a new active version with the content of the restored one and a note' do
      old = create_version(display_name: 'Ana', persona: 'Recepcionista', tone: 'Formal', instructions: 'Agende consultas',
                           greeting: 'Olá!', max_response_chars: 300, model: 'openai/gpt-5-mini', note: 'Primeira')
      create_version(display_name: 'Bia')

      restored = old.restore!(author: super_admin)

      expect(restored).to have_attributes(
        number: 3, display_name: 'Ana', persona: 'Recepcionista', tone: 'Formal', instructions: 'Agende consultas',
        greeting: 'Olá!', max_response_chars: 300, model: 'openai/gpt-5-mini', author_id: super_admin.id,
        note: 'Restored from version 1'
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
