# Versions of the agent configuration of a team. Every save creates a new version and activates
# it, unless it is saved as a draft (to be tried in the playground first) (AutomatoAgents::AgentVersion);
# there is no edit nor destroy, and restoring an older version or a draft creates a new active one
# with its content.
class SuperAdmin::AutomatoAgents::AgentVersionsController < SuperAdmin::AutomatoAgents::ApplicationController
  # With team_id, the form starts from the team's active version.
  def new
    version = new_resource(prefilled_attributes)
    authorize_resource(version)
    render locals: { page: Administrate::Page::Form.new(dashboard, version) }
  end

  def create
    version = new_resource(resource_params)
    version.author = current_super_admin
    authorize_resource(version)
    return render_form(version, :new) unless version.save

    redirect_to [namespace, version], notice: translate_with_resource('create.success'), status: :see_other
  end

  # A version whose handoff destination is no longer of the account (a team deleted since) cannot
  # be restored as it is: the errors are shown on its page.
  def restore
    version = requested_resource.restore!(author: current_super_admin)
    notice = t('automato_agents.super_admin.agent_versions.restored', number: requested_resource.number, new_number: version.number)
    redirect_to [namespace, version], notice: notice, status: :see_other
  rescue ActiveRecord::RecordInvalid => e
    # the Super Admin renders flashes as HTML; team and agent names come from the account
    alert = t('automato_agents.super_admin.agent_versions.restore_failed', errors: ERB::Util.html_escape(e.record.errors.full_messages.to_sentence))
    redirect_to [namespace, requested_resource], flash: { error: alert }, status: :see_other
  end

  private

  # The handoff rules and the tools come from structured fields (AutomatoAgents::HandoffRulesField,
  # AutomatoAgents::AgentToolsField), the procedures from JSON text (AutomatoAgents::ProceduresField).
  def resource_params
    permitted = super.to_h
    permitted[:handoff_rules] = ::AutomatoAgents::HandoffRulesField.stored_value(permitted[:handoff_rules]) if permitted.key?(:handoff_rules)
    permitted[:tools] = ::AutomatoAgents::AgentToolsField.stored_value(permitted[:tools]) if permitted.key?(:tools)
    permitted[:procedures] = ::AutomatoAgents::ProceduresField.stored_value(permitted[:procedures]) if permitted.key?(:procedures)
    permitted
  end

  # index?team_id= lists the versions of one team
  def scoped_resource
    versions = resource_class.includes(:team, :author)
    params[:team_id].present? ? versions.where(team_id: params[:team_id]) : versions
  end

  def prefilled_attributes
    team = ::AutomatoAgents::Team.find_by(id: params[:team_id])
    return {} if team.nil?

    content = team.active_version&.attributes&.slice(*::AutomatoAgents::AgentVersion::CONTENT_ATTRIBUTES) || {}
    content.merge('team_id' => team.id)
  end
end
