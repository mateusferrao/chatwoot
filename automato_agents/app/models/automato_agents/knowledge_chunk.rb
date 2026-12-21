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
  # The text search configuration of the full-text GIN index on content.
  TEXT_SEARCH_CONFIG = 'portuguese'.freeze
  # A word of a full-text query: letters and digits, hyphenated words (e-mail) kept whole.
  QUERY_WORD = /[\p{L}\p{N}]+(?:-[\p{L}\p{N}]+)*/

  belongs_to :account
  belongs_to :team, class_name: 'AutomatoAgents::Team'
  belongs_to :knowledge_source, class_name: 'AutomatoAgents::KnowledgeSource', inverse_of: :chunks

  has_neighbors :embedding

  # The chunks whose content has any of the words of text (stemmed in Portuguese, stop words
  # ignored), the highest ts_rank first, which each chunk carries as fts_rank; none when text has no
  # words. The words are joined with "or" for websearch_to_tsquery, so a question matches the
  # chunks that have some of its words (with "and", "quanto custa o plano anual?" would need
  # "quanto" and "custa" in the chunk), and no character of the customer becomes an operator.
  # One-letter words are left out: "é" is not a Portuguese stop word and would match almost every
  # chunk. The to_tsvector expression is the one of the GIN index, so the index is used.
  def self.matching_text(text)
    words = text.to_s.scan(QUERY_WORD).select { |word| word.length > 1 }
    return none if words.empty?

    query = words.join(' or ')
    where(Arel::Nodes::InfixOperation.new('@@', content_tsvector, text_tsquery(query)))
      .select(arel_table[Arel.star], text_rank(query).as('fts_rank'))
      .order(Arel::Nodes::Descending.new(text_rank(query)))
  end

  def self.content_tsvector
    Arel::Nodes::NamedFunction.new('to_tsvector', [Arel::Nodes.build_quoted(TEXT_SEARCH_CONFIG), arel_table[:content]])
  end

  def self.text_tsquery(query)
    Arel::Nodes::NamedFunction.new('websearch_to_tsquery', [Arel::Nodes.build_quoted(TEXT_SEARCH_CONFIG), Arel::Nodes.build_quoted(query)])
  end

  # A new node on each call: Arel aliases a function node in place.
  def self.text_rank(query)
    Arel::Nodes::NamedFunction.new('ts_rank', [content_tsvector, text_tsquery(query)])
  end
  private_class_method :content_tsvector, :text_tsquery, :text_rank
end
