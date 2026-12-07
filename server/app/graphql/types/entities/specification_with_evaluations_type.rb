module Types::Entities
  class SpecificationWithEvaluationsType < Types::BaseObject
    field :specification, Types::Entities::SpecificationType, null: false
    field :evaluations, [ Types::Entities::SpecificationEvaluationType ], null: false
    field :total_points, Int, null: true
    field :predicted_significance, Types::AssertionSignificanceType, null: true
  end
end
