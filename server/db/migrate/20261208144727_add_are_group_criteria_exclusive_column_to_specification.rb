class AddAreGroupCriteriaExclusiveColumnToSpecification < ActiveRecord::Migration[8.1]
  def change
    add_column :specifications, :are_group_criteria_exclusive, :boolean, null: false, default: false
  end
end
