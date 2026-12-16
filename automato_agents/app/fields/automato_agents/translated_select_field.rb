require 'administrate/field/select'

# A select of stored values shown by their translated names (the Super Admin select shows stored
# values titleized). Options: collection (the stored values) and i18n_scope (where each value's
# name is, as "<i18n_scope>.<value>").
class AutomatoAgents::TranslatedSelectField < Administrate::Field::Select
  def selectable_options
    options.fetch(:collection).map { |value| [label_for(value), value] }
  end

  def label
    label_for(data)
  end

  private

  def label_for(value)
    I18n.t("#{options.fetch(:i18n_scope)}.#{value}")
  end
end
