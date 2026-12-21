require 'rails_helper'

RSpec.describe AutomatoAgents::PlaygroundSession do
  let(:team) { create(:automato_agents_team) }
  let(:session) { create(:automato_agents_playground_session, team: team) }

  def run_answering(message, status: 'succeeded')
    AutomatoAgents::Run.create!(account: team.account, team: team, playground_session: session, status: status, trigger_message_id: message.id)
  end

  it 'takes the account of its team and only a version of that team' do
    expect(session.account).to eq(team.account)

    other_version = create(:automato_agents_agent_version)
    session.agent_version = other_version
    expect(session).not_to be_valid
    expect(session.errors[:agent_version]).to eq(['must be a version of the team'])

    session.agent_version = create(:automato_agents_agent_version, team: team, draft: true)
    expect(session).to be_valid
  end

  describe 'whether it takes customer messages' do
    it 'takes them while no turn is due and it was not handed off' do
      expect(session).to be_accepts_messages

      message = session.messages.create!(role: 'customer', content: 'Oi')
      expect(session).to be_awaiting_reply
      expect(session.unanswered_customer_messages).to eq([message])

      run = run_answering(message, status: 'running')
      expect(session).to be_awaiting_reply
      expect(session.unanswered_customer_messages).to be_empty

      run.update!(status: 'failed')
      expect(session).to be_accepts_messages

      session.update!(handed_off_rule: 'human_request')
      expect(session).not_to be_accepts_messages
    end

    it 'counts as unanswered only the customer messages after the last one a turn took' do
      first = session.messages.create!(role: 'customer', content: 'Oi')
      run_answering(first)
      session.messages.create!(role: 'agent', content: 'Olá!')
      second = session.messages.create!(role: 'customer', content: 'Tudo bem?')

      expect(session.unanswered_customer_messages).to eq([second])
    end
  end

  it 'adds up the cost of its runs' do
    message = session.messages.create!(role: 'customer', content: 'Oi')
    run_answering(message).update!(cost_usd: BigDecimal('0.0001'))
    run_answering(message).update!(cost_usd: BigDecimal('0.0002'))

    expect(session.total_cost_usd).to eq(BigDecimal('0.0003'))
  end

  describe 'messages' do
    it 'needs the text or an attachment of a customer message' do
      empty = session.messages.build(role: 'customer', content: ' ')
      expect(empty).not_to be_valid
      expect(empty.errors.full_messages).to eq(['Write a message or attach a file'])

      empty.attachments.build(file_type: 'image', file: { io: StringIO.new('png'), filename: 'foto.png', content_type: 'image/png' })
      expect(empty).to be_valid
      expect(session.messages.build(role: 'robot', content: 'Oi')).not_to be_valid
    end
  end

  it 'leaves with a team that never ran' do
    session.messages.create!(role: 'customer', content: 'Oi')

    team.destroy!

    expect([described_class.count, AutomatoAgents::PlaygroundMessage.count]).to eq([0, 0])
  end
end
