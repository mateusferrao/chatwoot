# The structured answer of the agent (one JSON object, enforced through the provider's structured
# outputs): its message to the customer ("resposta") and whether the conversation goes to a person
# ("passagem"), by one of the handoff rules that are on (AutomatoAgents::HandoffRules) or "nenhuma".
class AutomatoAgents::Agents::Reply
  NO_HANDOFF = 'nenhuma'.freeze
  # The value the agent marks for each rule, in pt-BR like the rest of what it reads.
  DECISIONS = { 'human_request' => 'pedido_humano', 'unknown_answer' => 'nao_sei', 'sensitive_topics' => 'tema_sensivel' }.freeze
  SCHEMA_NAME = 'resposta_do_agente'.freeze

  # The agent answered with JSON outside the schema (a missing key, a handoff that is off...).
  class InvalidError < StandardError
  end

  attr_reader :text, :rule

  # The response_schema of the agent: the handoff values are only the rules that are on. The
  # handoff comes first, so the model decides it before it writes the message, which then agrees
  # with it (the order of the properties reaches the provider as it is here).
  def self.schema(rules)
    {
      'name' => SCHEMA_NAME,
      'strict' => true,
      'schema' => {
        'type' => 'object',
        'properties' => {
          'passagem' => { 'type' => 'string', 'enum' => rules.enabled_decision_rules.map { |rule| DECISIONS.fetch(rule) } + [NO_HANDOFF] },
          'resposta' => { 'type' => 'string', 'description' => 'A mensagem para o cliente.' }
        },
        'required' => %w[passagem resposta],
        'additionalProperties' => false
      }
    }
  end

  # output: the agent answer parsed from JSON (Agents::RunResult#output).
  def self.parse!(output, rules)
    error = JSONSchemer.schema(schema(rules)['schema']).validate(output).first
    raise InvalidError, "the agent answer does not follow its schema at '#{error['data_pointer']}' (#{error['type']})" if error

    new(output['resposta'], DECISIONS.key(output['passagem']))
  end

  # rule: the handoff rule the agent chose, nil for none.
  def initialize(text, rule)
    @text = text
    @rule = rule
  end
end
