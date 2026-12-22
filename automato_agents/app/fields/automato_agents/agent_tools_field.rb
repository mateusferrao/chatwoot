require 'administrate/field/base'

# The tools (actions) of an agent version (AutomatoAgents::AgentTools) as structured fields: each
# tool on or off, and add_label with the labels of the account of the version's team, one checkbox
# each. .stored_value turns the posted tools into the stored hash.
class AutomatoAgents::AgentToolsField < Administrate::Field::Base
  def self.permitted_attribute(_attribute, _options = nil)
    { tools: { 'add_label' => [:enabled, { labels: [] }] } }
  end

  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  # posted: the permitted tools params (blank strings already nil). The form posts an empty label
  # so that no label checked still posts the list. A tool posted in another shape (e.g. a list) is
  # kept as posted, for the version validation to reject.
  def self.stored_value(posted)
    posted.to_h.slice(*AutomatoAgents::AgentTools::TOOLS).to_h do |tool, values|
      next [tool, values] unless values.is_a?(Hash)

      [tool, { 'enabled' => values['enabled'] == '1', 'labels' => Array(values['labels']).compact_blank }]
    end
  end

  def tools
    @tools ||= AutomatoAgents::AgentTools.new(data)
  end

  def tool_names
    AutomatoAgents::AgentTools::TOOLS
  end

  # The labels of the account to choose from, and the ones of the version no longer in it (deleted
  # since), still checked so the validation tells why the version cannot be saved with them.
  def label_options
    account_labels = account ? account.labels.pluck(:title) : []
    account_labels | tools.labels
  end

  def account?
    account.present?
  end

  private

  def account
    resource.team&.account
  end
end
