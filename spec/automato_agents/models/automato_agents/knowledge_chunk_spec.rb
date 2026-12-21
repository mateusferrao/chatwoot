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

  describe '.matching_text' do
    it 'finds the chunks with any of the stemmed Portuguese words of the text, the best ts_rank first' do
      once = chunk('Pedimos o comprovante.', vector(1.0))
      twice = chunk('Confirmamos a compra pelo e-mail; sem e-mail da compra, a equipe pergunta.', vector(1.0))
      chunk('Atendemos aos sábados.', vector(1.0))

      found = described_class.where(team_id: team.id).matching_text('Qual é o e-mail das compras? Mando o comprovante?')

      expect(found.to_a).to eq([twice, once])
      expect(found.first.fts_rank).to be > found.second.fts_rank
    end

    it 'leaves out one-letter words, which no stop word list removes, and matches nothing without words' do
      chunk('É de segunda a sexta. E aos sábados é com hora marcada.', vector(1.0))

      expect(described_class.matching_text('é o e a ?')).to be_empty
      expect(described_class.matching_text(' -!? ')).to be_empty
    end

    it 'takes any text, without operators from the customer' do
      kept = chunk('O reembolso sai em até 7 dias úteis.', vector(1.0))

      expect(described_class.matching_text('reembolso -prazo "sai em" OR <-> & | !(:*')).to eq([kept])
    end

    it 'uses the full-text GIN index of the content' do
      chunk('Pedimos o e-mail de compra.', vector(1.0))

      plan = described_class.transaction do
        # temporary diagnostic: the tiny test table would otherwise be read sequentially
        described_class.connection.execute('SET LOCAL enable_seqscan = off')
        described_class.matching_text('e-mail').explain.inspect
      end

      expect(plan).to include('index_automato_agents_knowledge_chunks_on_content_fts')
    end
  end
end
