# The playground of the agent teams: test conversations with the agent of a team, typed as the
# customer and answered by AutomatoAgents::Playground::TurnJob (AutomatoAgents::PlaygroundSession).
# A session is opened with a team and one of its versions (a draft too), from the team page, the
# version page or the form; it is never edited nor destroyed.
class SuperAdmin::AutomatoAgents::PlaygroundSessionsController < SuperAdmin::AutomatoAgents::ApplicationController
  helper ::AutomatoAgents::PlaygroundHelper

  def show
    render locals: { playground_session: requested_resource }
  end

  # With team_id, the form lists the versions of the team, agent_version_id (or the active one)
  # picked. Without it, it only asks for the team.
  def new
    playground_session = new_resource(team_id: params[:team_id], agent_version_id: params[:agent_version_id])
    playground_session.agent_version_id ||= playground_session.team&.active_version_id
    authorize_resource(playground_session)
    render locals: { playground_session: playground_session }
  end

  def create
    playground_session = new_resource(resource_params)
    playground_session.author = current_super_admin
    authorize_resource(playground_session)
    return render(:new, locals: { playground_session: playground_session }, status: :unprocessable_entity) unless playground_session.save

    redirect_to [namespace, playground_session], notice: translate_with_resource('create.success'), status: :see_other
  end

  # A customer message, with text, attachments or both; its turn runs in the agents worker.
  def messages
    playground_session = requested_resource
    closed_reason = closed_reason(playground_session)
    return reject_message(playground_session, t("automato_agents.super_admin.playground_sessions.closed.#{closed_reason}")) if closed_reason

    return reject_message(playground_session, t('automato_agents.super_admin.playground_sessions.invalid_files')) unless uploads_only?

    message = playground_session.messages.build(role: 'customer', content: message_params[:content])
    uploads.each { |upload| message.attachments << ::AutomatoAgents::PlaygroundAttachment.from_upload(upload) }
    return reject_message(playground_session, message.errors.full_messages.to_sentence) unless message.save

    ::AutomatoAgents::Playground::TurnJob.perform_later(playground_session.id)
    redirect_to [namespace, playground_session], status: :see_other
  end

  private

  def scoped_resource
    resource_class.includes(:account, :team, :agent_version, :author)
  end

  def message_params
    params.permit(:content, files: [])
  end

  # Why the session takes no message now, nil when it does.
  def closed_reason(playground_session)
    if playground_session.handed_off?
      'handed_off'
    elsif playground_session.awaiting_reply?
      'awaiting_reply'
    end
  end

  # A file input left empty may come as a blank value.
  def uploads
    Array(message_params[:files]).compact_blank
  end

  def uploads_only?
    uploads.all?(ActionDispatch::Http::UploadedFile)
  end

  # The Super Admin renders flashes as HTML.
  def reject_message(playground_session, error)
    playground_session.messages.reset
    flash.now[:error] = ERB::Util.html_escape(error)
    render :show, locals: { playground_session: playground_session }, status: :unprocessable_entity
  end
end
