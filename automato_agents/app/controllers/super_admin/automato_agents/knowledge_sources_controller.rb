# The knowledge base of the agent teams: files and FAQs, turned into chunks by
# AutomatoAgents::Knowledge::IngestJob (enqueued by the model when created or edited).
class SuperAdmin::AutomatoAgents::KnowledgeSourcesController < SuperAdmin::AutomatoAgents::ApplicationController
  # With team_id, the form starts with the team picked.
  def new
    source = new_resource(team_id: params[:team_id], kind: 'file')
    authorize_resource(source)
    render locals: { page: Administrate::Page::Form.new(dashboard, source) }
  end

  # Extracts the text again and rebuilds the chunks.
  def reprocess
    requested_resource.reprocess!
    redirect_to [namespace, requested_resource], notice: t('automato_agents.super_admin.knowledge_sources.reprocessing'), status: :see_other
  end

  private

  # index?team_id= lists the sources of one team. The list leaves out the extracted texts (up to
  # 1M characters each), which only the source page shows.
  def scoped_resource
    sources = resource_class.includes(:team)
    sources = sources.select(resource_class.column_names - ['extracted_text']) if action_name == 'index'
    params[:team_id].present? ? sources.where(team_id: params[:team_id]) : sources
  end
end
