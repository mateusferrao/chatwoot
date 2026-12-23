# An answer of the agent that tells the customer the conversation went to a person while its
# handoff is "nenhuma" (Agents::Reply::NO_HANDOFF): the customer would wait for someone who never
# comes. Agents::Execution asks the model once more to agree the two (CORRECTION).
#
# The check is a conservative pt-BR pattern, a handoff verb whose destination is a person or the
# team, right after the verb or after what is handed off (the customer's case, conversation,
# service or request, "você"):
# - active, first person, past or present: "passei para a nossa equipe", "vou te passar para um
#   atendente", "estou transferindo seu atendimento para o setor financeiro";
# - passive: "seu caso foi encaminhado para a equipe", "sua conversa está sendo transferida ao setor".
# Something else handed over ("vou te passar o e-mail da equipe", "encaminhei o link, o time
# responde") or another sense ("já passei por isso com outras pessoas") does not match.
module AutomatoAgents::Agents::HandoffClaim
  OBJECT = '(?:seu\s+caso|sua\s+conversa|seu\s+atendimento|sua\s+solicita[cç][aã]o|voc[eê])'.freeze
  ACTIVE_VERB = '(?:te\s+)?(?:passei|encaminhei|transferi|repassei|direcionei)|' \
                '(?:estou|vou|j[aá]\s+vou)\s+(?:te\s+)?' \
                '(?:passar|passando|encaminhar|encaminhando|transferir|transferindo|repassar|repassando|direcionar|direcionando)'.freeze
  PASSIVE_VERB = '(?:j[aá]\s+)?(?:foi|ser[aá]|est[aá]\s+sendo)\s+(?:passad|encaminhad|transferid|repassad|direcionad)[oa]'.freeze
  DESTINATION = '(?:para|pra|ao|à)\s+(?:(?:a|o|um|uma|nossa|nosso|nossas|nossos|alguém\s+d[ao])\s+)*' \
                '(?:equipe|atendentes?|pessoas?|time|setor|especialistas?)\b'.freeze
  PATTERN = /\b(?:(?:#{ACTIVE_VERB})(?:\s+#{OBJECT})?|#{OBJECT}\s+#{PASSIVE_VERB})\s+#{DESTINATION}/i
  CORRECTION = "Sua resposta diz que a conversa foi passada para a equipe, mas a passagem está 'nenhuma'. Se nenhuma regra " \
               'de passagem se aplica, reescreva a resposta sem dizer que passou a conversa; marque a passagem só se uma regra ' \
               'se aplicar de fato.'.freeze

  # output: the agent answer parsed from JSON (Agents::Reply).
  def self.claimed?(output)
    output.is_a?(Hash) && output['passagem'] == AutomatoAgents::Agents::Reply::NO_HANDOFF && output['resposta'].to_s.match?(PATTERN)
  end
end
