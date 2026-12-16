require "set"

class OrganizationContributions < Report
  attr_reader :start_date, :end_date, :all_org_ids

  def self.name
    "Organization Contributions"
  end

  def self.description
    "Count contributions from an organization over a specified timespan."
  end

  def self.inputs
    {
      organization_id: Organization.order(:name).all.to_a,
      start_date: :date,
      end_date: :date,
      include_suborgs: :boolean,
    }
  end

  def setup(start_date:, end_date:, include_suborgs:, organization_id:)
    @start_date = Date.parse(start_date).beginning_of_day
    @end_date = Date.parse(end_date).end_of_day

    org = Organization.find(organization_id)
    if include_suborgs
      sub_groups = org.groups
      @all_org_ids = [ org.id ] + sub_groups.map(&:id)
    else
      @all_org_ids = org.id
    end
  end

  def headers
    [ "Contribution Type", "Count" ]
  end

  def execute
    data << [ "Assertions Submitted", SubmitAssertionActivity.where(organization_id: all_org_ids, created_at: (start_date..end_date)).count ]
    data << [ "Evidence Submitted", SubmitEvidenceItemActivity.where(organization_id: all_org_ids, created_at: (start_date..end_date)).count ]
    data << [ "Comments Made", CommentActivity.where(organization_id: all_org_ids, created_at: (start_date..end_date)).count ]
    data << [ "Revisions Suggested", Event.where(organization_id: all_org_ids, action: "revision suggested", created_at: (start_date..end_date)).count ]
    data << [ "Accepted Revisions Proposed by Organization", calculate_contribution("revision accepted", "revision suggested") ]
    data << [ "Accepted Evidence Submitted by Organization", calculate_contribution("accepted", "submitted") ]
    data << [ "Accepted Assertions Submitted by Organization", calculate_contribution("assertion accepted", "assertion submitted") ]
  end

  private
  def calculate_contribution(accept_event_name, submission_event_name)
    contributed_by_org = Set.new
    org_ids = Array(all_org_ids)
    submissions = Event.where(action: submission_event_name, organization_id: org_ids)
    Event.where(action: accept_event_name, created_at: (start_date..end_date)).find_each do |e|
      if accept_event_name == "revision accepted"
        next unless e.originating_object_id
        match = e.slice(:originating_object_type, :originating_object_id)
      else
        match = e.slice(:subject_type, :subject_id)
      end

      next if contributed_by_org.include?(match)

      if org_ids.include?(e.organization_id) || submissions.exists?(match)
        contributed_by_org << match
      end
    end
    contributed_by_org.size
  end
end
