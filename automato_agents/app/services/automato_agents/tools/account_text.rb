# A text of the account (a label or attribute description, a list value, a format hint, typed in
# the Chatwoot settings) as data for a tool description or a message to the model: one line,
# without angle brackets that would open a tag of the instructions
# (Agents::Builder::NEUTRAL_BRACKETS), and short.
module AutomatoAgents::Tools::AccountText
  def self.clean(text, max_chars)
    text.to_s.squish.tr(*AutomatoAgents::Agents::Builder::NEUTRAL_BRACKETS).truncate(max_chars)
  end
end
