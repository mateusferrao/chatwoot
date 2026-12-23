# An answer of the agent that tells the customer the conversation went to a person while its
# handoff is "nenhuma" (Agents::Reply::NO_HANDOFF): the customer would wait for someone who never
# comes. Agents::Execution asks the model once more to agree the two (CORRECTION).
#
# The check is a conservative pt-BR pattern: a handoff verb in the first person, past or present
# ("passei", "encaminhei", "transferi", "repassei", "estou passando", "vou passar"...), followed in
# the same sentence by "equipe", "atendente", "pessoa", "time" or "setor". "A equipe atende de
# segunda a sexta" or "posso passar para a equipe" do not match.
module AutomatoAgents::Agents::HandoffClaim
  VERBS = 'passei|encaminhei|transferi|repassei|direcionei|' \
          '(?:estou|vou|j[aá]\s+vou)\s+(?:te\s+)?(?:passar|passando|encaminhar|encaminhando|transferir|transferindo|repassar|repassando)'.freeze
  PATTERN = /\b(?:#{VERBS})\b[^.!?\n]{0,60}?\b(?:equipe|atendentes?|pessoas?|time|setor)\b/i
  CORRECTION = "Sua resposta diz que passou a conversa para a equipe, mas a passagem está 'nenhuma'. Ou marque a passagem " \
               'adequada, ou reescreva a resposta sem dizer isso.'.freeze

  # output: the agent answer parsed from JSON (Agents::Reply).
  def self.claimed?(output)
    output.is_a?(Hash) && output['passagem'] == AutomatoAgents::Agents::Reply::NO_HANDOFF && output['resposta'].to_s.match?(PATTERN)
  end
end
