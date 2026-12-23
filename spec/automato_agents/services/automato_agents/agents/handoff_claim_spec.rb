require 'rails_helper'

RSpec.describe AutomatoAgents::Agents::HandoffClaim do
  def claimed?(text, handoff = 'nenhuma')
    described_class.claimed?('resposta' => text, 'passagem' => handoff)
  end

  it 'finds an answer that says the conversation went to a person while the handoff is nenhuma' do
    [
      # seen in production (playground #12, run #61)
      'Já registrei seu caso e passei para a nossa equipe, que vai te responder por aqui.',
      'Encaminhei sua solicitação ao setor financeiro.',
      'Estou transferindo você para um atendente.',
      'Vou passar seu atendimento para o nosso time.',
      'Transferi sua conversa para uma pessoa da equipe.',
      'Já repassei tudo para a Equipe de suporte!'
    ].each do |text|
      expect(claimed?(text)).to be(true), text
    end
  end

  it 'leaves out the answers that only talk about the team, and the ones with a handoff' do
    [
      'A equipe atende de segunda a sexta, das 9h às 18h.',
      'Se quiser, posso passar seu contato para a equipe.',
      'Nossa equipe vai analisar o seu pedido de reembolso.',
      'Passei o link do curso para você ontem. Conseguiu acessar?',
      'Você pode falar com um atendente pelo e-mail suporte@exemplo.com.'
    ].each do |text|
      expect(claimed?(text)).to be(false), text
    end
    expect(claimed?('Já passei para a nossa equipe.', 'pedido_humano')).to be(false)
    expect(described_class.claimed?(nil)).to be(false)
  end
end
