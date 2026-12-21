require 'administrate/field/active_storage'

# The file of a knowledge source: the Active Storage field, shown by name and size (the Super
# Admin form partial of Field::ActiveStorage previews images only), with the file types the base
# reads.
class AutomatoAgents::KnowledgeFileField < Administrate::Field::ActiveStorage
  ACCEPT = '.pdf,.docx,.xlsx,.txt,.csv'.freeze

  def self.searchable?
    false
  end

  def self.sortable?
    false
  end

  def attachment
    data.attachment if attached?
  end
end
