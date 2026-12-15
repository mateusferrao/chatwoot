# == Schema Information
#
# Table name: automato_agents_agent_versions
#
#  id                 :bigint           not null, primary key
#  display_name       :string           not null
#  greeting           :text
#  instructions       :text
#  max_response_chars :integer
#  model              :string
#  note               :text
#  number             :integer          not null
#  persona            :text
#  tone               :text
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  account_id         :bigint           not null
#  author_id          :bigint
#  team_id            :bigint           not null
#
# Indexes
#
#  index_automato_agents_agent_versions_on_account_id           (account_id)
#  index_automato_agents_agent_versions_on_team_id_and_number  (team_id,number) UNIQUE
#
# The agent configuration of a team, saved from the Super Admin. Every save creates a new
# immutable version, numbered per team, and makes it the team's active version (in the same
# transaction). Restoring an older version creates a new one with its content, so the history
# stays linear.
class AutomatoAgents::AgentVersion < ApplicationRecord
  # What a version configures; restoring copies these.
  CONTENT_ATTRIBUTES = %w[display_name persona tone instructions greeting max_response_chars model].freeze

  belongs_to :account
  belongs_to :team, class_name: 'AutomatoAgents::Team', inverse_of: :agent_versions
  # the Super Admin who saved it (nil when saved from the console)
  belongs_to :author, class_name: 'User', optional: true

  validates :display_name, presence: true, length: { maximum: 255 }
  validates :model, length: { maximum: 255 }
  # blank: no limit
  validates :max_response_chars, numericality: { only_integer: true, greater_than_or_equal_to: 50, less_than_or_equal_to: 4000 }, allow_nil: true

  before_validation :assign_account, on: :create
  before_create :assign_number
  after_create :activate

  def readonly?
    persisted? || super
  end

  def active?
    team.active_version_id == id
  end

  def restore!(author:)
    self.class.create!(
      team: team,
      author: author,
      note: I18n.t('automato_agents.agent_versions.restored_note', number: number),
      **attributes.slice(*CONTENT_ATTRIBUTES)
    )
  end

  private

  def assign_account
    self.account_id = team&.account_id
  end

  # The team row lock serializes concurrent saves of the same team, so each one sees the
  # number the previous one took (the unique index is the last line of defense).
  def assign_number
    team.lock!
    self.number = team.agent_versions.maximum(:number).to_i + 1
  end

  # Only the version pointer changes, so the team validations (e.g. an inbox now linked to
  # another bot) are not the version's to pass: they would fail its save with no error to show.
  def activate
    team.active_version = self
    team.save!(validate: false)
  end
end
