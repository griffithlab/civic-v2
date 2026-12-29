module Types::Entities
  class AssertionType < Types::BaseObject
    implements Types::Interfaces::Commentable
    implements Types::Interfaces::Flaggable
    implements Types::Interfaces::WithRevisions
    implements Types::Interfaces::EventSubject
    implements Types::Interfaces::EventOriginObject
    implements Types::Interfaces::WithDescription

    field :id, Int, null: false
    field :name, String, null: false
    field :molecular_profile, Types::Entities::MolecularProfileType, null: false
    field :significance, Types::AssertionSignificanceType, null: false
    field :summary, String, null: false
    field :disease, Types::Entities::DiseaseType, null: true
    field :therapies, [ Types::Entities::TherapyType ], null: false
    field :therapy_interaction_type, Types::TherapyInteractionType, null: true
    field :assertion_direction, Types::AssertionDirectionType, null: false
    field :assertion_type, Types::AssertionTypeType, null: false
    field :phenotypes, [ Types::Entities::PhenotypeType ], null: false
    field :status, Types::AssertionStatusType, null: false
    field :variant_origin, Types::VariantOriginType, null: false
    field :regulatory_approval, GraphQL::Types::Boolean, null: true
    field :regulatory_approval_last_updated, GraphQL::Types::ISO8601DateTime, null: true
    field :fda_companion_test, GraphQL::Types::Boolean, null: true
    field :fda_companion_test_last_updated, GraphQL::Types::ISO8601DateTime, null: true
    field :nccn_guideline, Types::Entities::NccnGuidelineType, null: true
    field :nccn_guideline_version, String, null: true
    field :acmg_codes, [ Types::Entities::AcmgCodeType ], null: false
    field :clingen_codes, [ Types::Entities::ClingenCodeType ], null: false
    field :amp_level, Types::AmpLevelType, null: true
    field :amp_category, Types::Entities::SpecificationCriterionType, null: true
    field :submission_event, Types::Entities::EventType, null: true
    field :submission_activity, Types::Activities::SubmitAssertionActivityType, null: false
    field :acceptance_event, Types::Entities::EventType, null: true
    field :rejection_event, Types::Entities::EventType, null: true
    field :withdrawal_event, Types::Entities::EventType, null: true
    field :evidence_items, [ Types::Entities::EvidenceItemType ], null: false
    field :evidence_items_count, Integer, null: false
    field :approvals, resolver: Resolvers::Approvals
    field :specifications, [ Types::Entities::SpecificationType ], null: true
    field :latest_specification, Types::Entities::SpecificationType, null: true
    field :specification_evaluations, [ Types::Entities::SpecificationEvaluationType ], null: false
    field :latest_specification_evaluations, [ Types::Entities::SpecificationEvaluationType ], null: false
    field :latest_specification_with_evaluations, Types::Entities::SpecificationWithEvaluationsType, null: true
    field :specifications_with_evaluations, [ Types::Entities::SpecificationWithEvaluationsType ], null: false

    def disease
      Loaders::RecordLoader.for(Disease).load(object.disease_id)
    end

    def therapies
      Loaders::AssociationLoader.for(Assertion, :therapies).load(object)
    end

    def phenotypes
      Loaders::AssociationLoader.for(Assertion, :phenotypes).load(object)
    end

    def latest_specification
      object.latest_specification
    end

    def latest_specification_evaluations
      latest_specification.then do |spec|
        Loaders::AssociationLoader.for(Assertion, :specification_evaluations).load(object).then do |evaluations|
          latest_evaluations = evaluations.select { |e| e.specification_criterion.specification_id == spec.id }
          latest_evaluations.sort_by { |e| spec.assessment_group_order.index(e.specification_criterion.assessment_group) }
        end
      end
    end

    def specification_evaluations
      Loaders::AssociationLoader.for(Assertion, :specification_evaluations).load(object)
    end

    def latest_specification_with_evaluations
      latest_specification.then do |spec|
        if spec
          latest_specification_evaluations.then do |se|
            pts = total_points(evaluations: se, evaluation_method: spec.evaluation_method)
            sig = predicted_significance(total_points: pts, clinical_significances: spec.clinical_significances, evaluation_method: spec.evaluation_method)
            {
              specification: spec,
              evaluations: se,
              total_points: pts,
              predicted_significance: sig,
            }
          end
        end
      end
    end

    def specifications_with_evaluations
      specifications.then do |specs|
        specification_evaluations.then do |se|
          grouped = se.group_by { |s| s.specification_criterion.specification_id }
          specs_with_evals = specs.map do |spec|
            evaluations = grouped[spec.id]
            pts = total_points(evaluations: evaluations, evaluation_method: spec.evaluation_method)
            sig = predicted_significance(total_points: pts, clinical_significances: spec.clinical_significances, evaluation_method: spec.evaluation_method)
            {
              specification: spec,
              evaluations: grouped[spec.id],
              total_points: pts,
              predicted_significance: sig,
              created_at: grouped[spec.id].first.created_at,
            }
          end
          specs_with_evals.sort_by { |s| s[:created_at] }.reverse
        end
      end
    end

    def acmg_codes
      load_codes(code_type: "acmg_codes")
    end

    def clingen_codes
      load_codes(code_type: "clingen_codes")
    end

    def amp_level
      load_evals(code_type: "amp_tiers").then do |evals|
        evaluation = evals.first
        if evaluation
          tier = evaluation.specification_criterion.criterion
          if evaluation.modifier
            tier + " - " + evaluation.modifier
          else
            tier
          end
        end
      end
    end

    def amp_category
      load_codes(code_type: "amp_tiers").first
    end

    def molecular_profile
      Loaders::RecordLoader.for(MolecularProfile).load(object.molecular_profile_id)
    end

    def regulatory_approval
      object.fda_regulatory_approval
    end

    def regulatory_approval_last_updated
      Loaders::AssociationLoader.for(Assertion, :revisions).load(object).then do | revisions |
        regulatory_revisions = revisions.select { |r| r.field_name == "fda_regulatory_approval" && r.status == "accepted" }
        if !regulatory_revisions.empty?
          regulatory_revisions.last.updated_at
        else
          nil
        end
      end
    end

    def fda_companion_test_last_updated
      Loaders::AssociationLoader.for(Assertion, :revisions).load(object).then do | revisions |
        regulatory_revisions = revisions.select { |r| r.field_name == "fda_companion_test" && r.status == "accepted" }
        if !regulatory_revisions.empty?
          regulatory_revisions.last.updated_at
        else
          nil
        end
      end
    end

    def nccn_guideline
      Loaders::AssociationLoader.for(Assertion, :nccn_guideline).load(object)
    end

    def submission_event
      Loaders::AssociationLoader.for(Assertion, :submission_event).load(object)
    end

    def submission_activity
      Loaders::AssociationLoader.for(Assertion, :submission_activity).load(object)
    end

    def acceptance_event
      Loaders::AssociationLoader.for(Assertion, :acceptance_event).load(object)
    end

    def rejection_event
      Loaders::AssociationLoader.for(Assertion, :rejection_event).load(object)
    end

    def withdrawal_event
      Loaders::AssociationLoader.for(Assertion, :withdrawal_event).load(object)
    end

    def approvals
      Loaders::AssociationLoader.for(Assertion, :approvals).load(object)
    end

    def specifications
      Loaders::AssociationLoader.for(Assertion, :specifications).load(object).then do |specs|
        specs.distinct
      end
    end

    def open_revision_count
      Loaders::AssociationCountLoader.for(object.class, association: :open_revisions).load(object.id).then do |count|
        Loaders::AssociationLoader.for(Assertion, :specification_evaluations).load(object).then do |evaluations|
          eval_counts = Promise.all(
            evaluations.map do |e|
              Loaders::AssociationCountLoader.for(SpecificationEvaluation, association: :open_revisions).load(e.id)
            end)

          eval_counts.then { |e_counts| e_counts.sum + count }
        end
      end
    end

    private
    def load_codes(code_type:)
      latest_specification_evaluations.then do |latest_evals|
        latest_specification.then do |latest_spec|
          latest_evals.select { |e| e.evaluation == "met" && latest_spec.specification_type == code_type }.map { |e| e.specification_criterion }
        end
      end
    end

    def load_evals(code_type:)
      latest_specification_evaluations.then do |latest_evals|
        latest_specification.then do |latest_spec|
          latest_evals.select { |e| e.evaluation == "met" && latest_spec.specification_type == code_type }
        end
      end
    end

    def total_points(evaluations:, evaluation_method:)
      if evaluation_method == "all_strength"
        total = 0
        evaluations.each do |evaluation|
          if evaluation.evaluation == "met"
            criterion = evaluation.specification_criterion
            if criterion.point_value
              total += criterion.point_value
            end
            if evaluation.modifier
              adjustment = criterion.modifiers[evaluation.modifier]
              total += adjustment
            end
          end
        end
        return total
      end
    end

    def predicted_significance(total_points:, clinical_significances:, evaluation_method:)
      if evaluation_method == "all_strength"
        if clinical_significances
          if clinical_significances.include?(total_points.to_s)
            return clinical_significances[total_points.to_s]
          end
          largest_clinical_significance = Array(clinical_significances).reduce { |max, current| current.first.to_i > max.first.to_i ? current : max }
          if points > largest_clinical_significance.first.to_i
            return largest_clinical_significance.second
          end
          smallest_clinical_significance = clinical_significances.reduce { |min, current| current.first.to_i < min.first.to_i ? current : min }
          if points < smallest_clinical_significance.first.to_i
            return smallest_clinical_significance.second
          end
        end
      end
    end
  end
end
