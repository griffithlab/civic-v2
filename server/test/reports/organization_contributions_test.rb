require "test_helper"

class OrganizationContributionsTest < ActiveSupport::TestCase
  setup do
    @submitter = organizations(:test_org)
    @reviewer = organizations(:other_org)
    @day = Time.zone.local(2025, 3, 6)
  end

  test "credits both organizations for assertions and evidence accepted during the report period" do
    assertion = ::Assertion.find(ActiveRecord::FixtureSet.identify(:accepted_assertion))
    evidence = evidence_items(:accepted_ei)
    record_event("assertion submitted", SubmitAssertionActivity, assertion, @submitter, @day - 1.day)
    record_event("assertion accepted", ModerateAssertionActivity, assertion, @reviewer, @day + 12.hours)
    record_event("submitted", SubmitEvidenceItemActivity, evidence, @submitter, @day)
    record_event("accepted", ModerateEvidenceItemActivity, evidence, @reviewer, @day + 12.hours)

    submitted = counts_for(@submitter)
    reviewed = counts_for(@reviewer)
    assert_equal 0, submitted.fetch("Assertions Submitted")
    assert_equal 1, submitted.fetch("Accepted Assertions Submitted by Organization")
    assert_equal 1, submitted.fetch("Accepted Evidence Submitted by Organization")
    assert_equal 1, reviewed.fetch("Accepted Assertions Submitted by Organization")
    assert_equal 1, reviewed.fetch("Accepted Evidence Submitted by Organization")
  end

  test "counts an assertion once across both roles and repeated acceptances" do
    assertion = activities(:assertion_submit_activity).subject
    record_event("assertion submitted", SubmitAssertionActivity, assertion, @submitter, @day)
    record_event("assertion accepted", ModerateAssertionActivity, assertion, @submitter, @day + 1.hour)
    record_event("assertion reverted", ModerateAssertionActivity, assertion, @submitter, @day + 2.hours)
    record_event("assertion accepted", ModerateAssertionActivity, assertion, @reviewer, @day + 3.hours)

    assert_equal 1, counts_for(@submitter).fetch("Accepted Assertions Submitted by Organization")
    assert_equal 1, counts_for(@reviewer).fetch("Accepted Assertions Submitted by Organization")
  end

  test "counts distinct revisions on the same item and excludes unrelated acceptances" do
    accepted = revisions(:accepted_revision)
    pending = revisions(:curator_revision_on_accepted)
    second = revisions(:editor_submitter_revision_on_accepted)
    record_event("revision suggested", SuggestRevisionSetActivity, accepted, @submitter, @day - 1.day)
    record_event("revision suggested", SuggestRevisionSetActivity, pending, @reviewer, @day + 1.hour)
    record_event("revision accepted", AcceptRevisionsActivity, accepted, @submitter, @day + 2.hours)
    record_event("revision suggested", SuggestRevisionSetActivity, second, @submitter, @day + 3.hours)
    record_event("revision accepted", AcceptRevisionsActivity, second, @reviewer, @day + 4.hours)

    assert_equal 2, counts_for(@submitter).fetch("Accepted Revisions Proposed by Organization")
    reviewed = counts_for(@reviewer)
    assert_equal 1, reviewed.fetch("Revisions Suggested")
    assert_equal 1, reviewed.fetch("Accepted Revisions Proposed by Organization")
  end

  test "includes suborganization acceptances without double counting the parent's submissions" do
    @reviewer.update!(parent: @submitter)
    evidence = evidence_items(:accepted_ei)
    record_event("submitted", SubmitEvidenceItemActivity, evidence, @submitter, @day)
    record_event("accepted", ModerateEvidenceItemActivity, evidence, @reviewer, @day + 1.hour)
    record_event("accepted", ModerateEvidenceItemActivity, evidence_items(:submitted_ei), @reviewer, @day + 2.hours)

    assert_equal 1, counts_for(@submitter).fetch("Accepted Evidence Submitted by Organization")
    counts = counts_for(@submitter, include_suborgs: true)
    assert_equal 2, counts.fetch("Accepted Evidence Submitted by Organization")
  end

  test "includes the entire end date and excludes midnight the following day" do
    assertion = activities(:assertion_submit_activity).subject
    other_assertion = activities(:submitted_assertion_by_editor_activity).subject
    last_second = @day.next_day - 1.second
    record_event("assertion submitted", SubmitAssertionActivity, assertion, @submitter, last_second)
    record_event("assertion submitted", SubmitAssertionActivity, other_assertion, @submitter, @day.next_day)
    record_event("assertion accepted", ModerateAssertionActivity, assertion, @reviewer, @day.next_day)

    counts = counts_for(@submitter)
    assert_equal 1, counts.fetch("Assertions Submitted")
    assert_equal 0, counts.fetch("Accepted Assertions Submitted by Organization")
  end

  private
  def counts_for(organization, include_suborgs: false)
    report = OrganizationContributions.new(
      organization_id: organization.id,
      include_suborgs: include_suborgs,
      start_date: @day.to_date.iso8601,
      end_date: @day.to_date.iso8601
    )
    report.perform
    assert_empty report.errors
    report.data.to_h
  end

  def record_event(action, activity_class, object, organization, time)
    subject = object.is_a?(Revision) ? object.subject : object
    user = users(:curator)
    activity = activity_class.create!(subject: subject, organization: organization, user: user, created_at: time)
    Event.create!(
      action: action,
      activity: activity,
      subject: subject,
      originating_object: object,
      originating_user: user,
      organization: organization,
      created_at: time
    )
  end
end
