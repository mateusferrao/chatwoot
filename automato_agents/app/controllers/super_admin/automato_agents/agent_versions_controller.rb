# Versions of the agent configuration of a team. Every save creates a new version and activates
# it (AutomatoAgents::AgentVersion); there is no edit nor destroy, and restoring an older version
# creates a new one with its content.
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

  def restore
    version = requested_resource.restore!(author: current_super_admin)
    notice = t('automato_agents.super_admin.agent_versions.restored', number: requested_resource.number, new_number: version.number)
    redirect_to [namespace, version], notice: notice, status: :see_other
  end

  private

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
