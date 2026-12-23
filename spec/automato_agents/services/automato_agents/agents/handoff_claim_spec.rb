require 'rails_helper'

RSpec.describe AutomatoAgents::Agents::HandoffClaim do
  def claimed?(text, handoff = 'nenhuma')
    described_class.claimed?('resposta' => text, 'passagem' => handoff)
  end

  it 'finds an answer that says the conversation went to a person while the handoff is nenhuma' do
    [
      # seen in production (playground #12, run #61)
      'Já registrei seu caso e passei para a nossa equipe, que vai continuar por aqui.',
      'Seu caso foi encaminhado para a equipe',
      'Vou te passar para um atendente',
      'Estou transferindo seu atendimento para o setor financeiro',
      'Sua solicitação está sendo transferida ao setor de cobrança.',
      'Já te encaminhei pra alguém da equipe.',
      'SEU CASO FOI ENCAMINHADO À EQUIPE'
    ].each do |text|
      expect(claimed?(text)).to be(true), text
    end
  end

  it 'leaves out the answers that hand over something else, talk about the team or have a handoff' do
    [
      'Vou te passar o passo a passo que a nossa equipe preparou',
      'Encaminhei o link de acesso por e-mail, qualquer dúvida o time de suporte responde',
      'Vou te encaminhar o contato do setor financeiro',
      'Vou te passar o e-mail da equipe',
      'Já passei por isso com outras pessoas',
      'Vou passar as instruções de acesso; se precisar, nossa equipe ajuda.',
      'A equipe atende de segunda a sexta, das 9h às 18h.',
      'Se quiser, posso passar seu contato para a equipe.'
    ].each do |text|
      expect(claimed?(text)).to be(false), text
    end
    expect(claimed?('Já passei para a nossa equipe.', 'pedido_humano')).to be(false)
    expect(described_class.claimed?(nil)).to be(false)
  end
end
