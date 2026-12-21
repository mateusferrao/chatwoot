# == Schema Information
#
# Table name: automato_agents_knowledge_chunks
#
#  id                  :bigint           not null, primary key
#  content             :text             not null
#  embedding           :vector(1536)
#  embedding_model     :string
#  position            :integer          not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  account_id          :bigint           not null
#  knowledge_source_id :bigint           not null
#  team_id             :bigint           not null
#
# Indexes
#
#  index_automato_agents_knowledge_chunks_on_account_id           (account_id)
#  index_automato_agents_knowledge_chunks_on_content_fts          (to_tsvector('portuguese'::regconfig, content)) USING gin
#  index_automato_agents_knowledge_chunks_on_embedding            (embedding) USING hnsw
#  index_automato_agents_knowledge_chunks_on_knowledge_source_id  (knowledge_source_id)
#  index_automato_agents_knowledge_chunks_on_team_id              (team_id)
#
# A searchable piece of a knowledge source: its text (content), its position in the source and
# its embedding, with the model that made it. Written in bulk by
# AutomatoAgents::Knowledge::IngestJob, which replaces all the chunks of a source at once.
class AutomatoAgents::KnowledgeChunk < ApplicationRecord
  belongs_to :account
  belongs_to :team, class_name: 'AutomatoAgents::Team'
  belongs_to :knowledge_source, class_name: 'AutomatoAgents::KnowledgeSource', inverse_of: :chunks

  has_neighbors :embedding
end
