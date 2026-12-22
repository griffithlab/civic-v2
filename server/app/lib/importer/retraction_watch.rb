require "csv"
module Importer
  class RetractionWatch
    RETRACTION_FLAG_TEXT = "Source has been marked as retracted by Retraction Watch"
    RESOLUTION_TEXT = "Source is no longer marked as retracted by Retraction Watch"
    REEVALUATION_FLAG_TEXT = "#{RESOLUTION_TEXT}. Re-evaluate EID for potential acceptance."
    STATUS_NOTICES = %w[Retraction Reinstatement].freeze

    Notice = Data.define(:nature, :date, :reasons) do
      def priority
        # The latest retraction or reinstatement decides status. Keep the retraction on a tie.
        [
          STATUS_NOTICES.include?(nature) ? 1 : 0,
          date,
          nature == "Retraction" ? 1 : 0,
          nature,
          reasons.to_s,
        ]
      end
    end

    attr_reader :file_path
    def initialize(file_path)
      @file_path = file_path
    end

    def import
      notices = notices_by_pubmed_id
      ActiveRecord::Base.transaction do
        sources = Source.where(source_type: "PubMed")
        sources.where(citation_id: notices.keys).or(sources.where(retracted: true)).find_each do |source|
          update_retraction_status(source, notices[source.citation_id])
        end
      end
    end

    private
    def notices_by_pubmed_id
      notices = {}
      CSV.foreach(file_path, headers: true, liberal_parsing: true, encoding: "iso-8859-1:utf-8") do |line|
        pubmed_ids = parse_pubmed_ids(line)
        next if pubmed_ids.empty?

        nature = line["RetractionNature"].to_s.strip

        date = DateTime.strptime(line["RetractionDate"].to_s, "%m/%d/%Y")
        notice = Notice.new(nature, date, line["Reason"].presence)
        pubmed_ids.each do |id|
          notices[id] = [ notices[id], notice ].compact.max_by(&:priority)
        end
      end

      notices
    end

    def parse_pubmed_ids(line)
      pubmed_ids = [ "RetractionPubMedID", "OriginalPaperPubMedID" ].map do |key|
        if line[key].present? && line[key] != "0"
          line[key]
        end
      end
      pubmed_ids.compact
    end

    def update_retraction_status(source, notice)
      was_retraction = source.retraction_nature == "Retraction"
      source.update!(
        retracted: notice.present?,
        retraction_nature: notice&.nature,
        retraction_date: notice&.date,
        retraction_reasons: notice&.reasons
      )

      if source.retraction_nature == "Retraction"
        source.evidence_items.each { |eid| flag_eid(eid, RETRACTION_FLAG_TEXT) }
      elsif was_retraction
        source.evidence_items.each do |eid|
          resolve_retraction_flags(eid)
          flag_eid(eid, REEVALUATION_FLAG_TEXT) if eid.status == "rejected"
        end
      end
    end

    def open_bot_flags(eid, text)
      eid.flags.select do |flag|
        flag.state == "open" &&
          flag.open_activity&.user_id == Constants::CIVICBOT_USER_ID &&
          flag.open_activity.note == text
      end
    end

    def flag_eid(eid, text)
      return if open_bot_flags(eid, text).any?

      cmd = Activities::FlagEntity.new(flagging_user: civicbot, flaggable: eid, note: text).perform
      raise cmd.errors.join(", ") unless cmd.succeeded?
    end

    def resolve_retraction_flags(eid)
      open_bot_flags(eid, RETRACTION_FLAG_TEXT).each do |flag|
        cmd = Activities::ResolveFlag.new(resolving_user: civicbot, flag: flag, note: RESOLUTION_TEXT).perform
        raise cmd.errors.join(", ") unless cmd.succeeded?
      end
    end

    def civicbot
      @civicbot ||= User.find(Constants::CIVICBOT_USER_ID)
    end
  end
end
