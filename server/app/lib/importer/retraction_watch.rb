require "csv"
module Importer
  class RetractionWatch
    RETRACTION_FLAG_TEXT = "Source has been marked as retracted by Retraction Watch"
    RESOLUTION_TEXT = "Source is no longer marked as retracted by Retraction Watch"
    REEVALUATION_FLAG_TEXT = "#{RESOLUTION_TEXT}. Re-evaluate EID for potential acceptance."
    STATUS_NOTICES = %w[Retraction Reinstatement].freeze
    REQUIRED_HEADERS = %w[RetractionPubMedID OriginalPaperPubMedID RetractionNature RetractionDate Reason]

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
      CSV.foreach(file_path, headers: true, return_headers: true, liberal_parsing: true, encoding: "iso-8859-1:utf-8") do |line|
        if line.header_row?
          missing = REQUIRED_HEADERS - line.headers
          raise ArgumentError, "Missing Retraction Watch columns: #{missing.join(', ')}" if missing.any?
          next
        end

        pubmed_ids = parse_pubmed_ids(line)
        next if pubmed_ids.empty?

        nature = line["RetractionNature"].to_s.strip
        raise ArgumentError, "Missing Retraction Watch notice type" if nature.empty?

        date = DateTime.strptime(line["RetractionDate"].to_s, "%m/%d/%Y")
        notice = Notice.new(nature, date, line["Reason"].presence)
        pubmed_ids.each do |id|
          notices[id] = [ notices[id], notice ].compact.max_by(&:priority)
        end
      end
      raise ArgumentError, "No PubMed IDs in Retraction Watch feed" if notices.empty?

      notices
    end

    def parse_pubmed_ids(line)
      [ "RetractionPubMedID", "OriginalPaperPubMedID" ].filter_map do |key|
        id = line[key].to_s.strip
        next if id.empty? || id == "0"
        raise ArgumentError, "Invalid Retraction Watch PubMed ID: #{id}" unless id.match?(/\A\d+\z/)

        id
      end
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
