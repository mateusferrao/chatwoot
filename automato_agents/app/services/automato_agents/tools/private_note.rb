# Writes a private note in the conversation, with the text of the model, as the team bot (the
# author of the agent answers). Only the team sees it: Chatwoot never sends a private message to
# the channel (Base::SendOnChannelService). A blank note or one over MAX_CHARS writes nothing, and
# the model is told why, so it can try again within the tool rounds of the turn.
#
# The model writes the note from what the customer says, so the text cannot mention anyone:
# Chatwoot notifies the users and teams a private note mentions ("(mention://user/<id>/<name>)",
# Messages::MentionService) and adds them as participants, and renders Liquid in outgoing messages
# (Liquidable), which could bring in a mention typed by the customer in the contact name. As
# Conversations::UnverifiedContactNoteService does for visitor values, the braces are dropped and
# the mention scheme is broken.
class AutomatoAgents::Tools::PrivateNote < AutomatoAgents::Tools::Base
  NAME = 'escrever_nota_interna'.freeze
  ARGUMENT = 'nota'.freeze
  MAX_CHARS = 2_000
  # One note per turn, with everything in it; a note of a later turn may bring something new.
  ONCE_PER_TURN = true
  DONE_BEFORE_SKIPS = false
  DESCRIPTION = 'Escreve uma nota interna na conversa, para a equipe. O cliente não vê a nota.'.freeze
  INSTRUCTION = "- #{NAME}: escreva uma nota interna para a equipe quando as instruções pedirem, no formato que elas derem " \
                "(até #{MAX_CHARS} caracteres), uma só por turno, com tudo nela. Escreva só fatos ditos na conversa ou dados " \
                'das instruções: não invente datas, horários nem dados; o que não souber, omita. ' \
                'Não diga ao cliente que escreveu uma nota.'.freeze

  # The note is long: the trace shows the tool and its status only.
  def self.trace_value(_input)
    nil
  end

  def self.done_summary(_output)
    'nota interna escrita'
  end

  def description
    DESCRIPTION
  end

  def parameters_schema
    {
      'type' => 'object',
      'properties' => {
        ARGUMENT => { 'type' => 'string', 'description' => "O texto da nota, com até #{MAX_CHARS} caracteres." }
      },
      'required' => [ARGUMENT],
      'additionalProperties' => false
    }
  end

  private

  def call_tool(arguments)
    text = safe_text(arguments[ARGUMENT.to_sym].to_s).strip
    return Result.new(status: 'blank', message: 'Nota vazia: nada foi escrito.') if text.empty?
    return too_long(text) if text.length > MAX_CHARS

    write(text) unless @simulated
    Result.new(status: 'written', message: 'Nota interna escrita.', details: { chars: text.length })
  end

  def safe_text(text)
    text.delete('{}').gsub(%r{mention://}i, 'mention: //')
  end

  def write(text)
    AutomatoAgents::Chatwoot::Replier.write_private_note(conversation: @conversation, agent_bot: @run.team.agent_bot, content: text)
  end

  def too_long(text)
    Result.new(
      status: 'too_long',
      message: "Nota longa demais (#{text.length} caracteres): nada foi escrito. Escreva de novo com até #{MAX_CHARS} caracteres.",
      details: { chars: text.length }
    )
  end
end
