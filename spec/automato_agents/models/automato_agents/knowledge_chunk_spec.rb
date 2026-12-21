require 'rails_helper'

RSpec.describe AutomatoAgents::KnowledgeChunk do
  let(:account) { create(:account) }
  let(:team) { create(:automato_agents_team, account: account) }
  let(:source) { create(:automato_agents_knowledge_source, team: team) }

  def vector(*head)
    head + Array.new(1536 - head.size, 0.0)
  end

  def chunk(content, embedding)
    described_class.create!(account: account, team: team, knowledge_source: source, position: 0, content: content, embedding: embedding,
                            embedding_model: 'openai/text-embedding-3-small')
  end

  it 'finds the nearest chunks by cosine distance (has_neighbors and the vector index)' do
    precos = chunk('Botox: R$ 1.200', vector(1.0, 0.0))
    horario = chunk('Abrimos aos sábados', vector(0.0, 1.0))

    nearest = described_class.where(team_id: team.id).nearest_neighbors(:embedding, vector(0.9, 0.1), distance: 'cosine').limit(2)

    expect(nearest.to_a).to eq([precos, horario])
    expect(nearest.first.neighbor_distance).to be < nearest.second.neighbor_distance
  end
end
