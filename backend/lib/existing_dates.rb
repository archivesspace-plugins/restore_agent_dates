class RestoreAgentDates
  # Dates the owners already have, which restored dates must not double
  class ExistingDates
    def initialize(db)
      @db = db
      @absorbed = Hash.new(0)
      @dated_relationships = {}
    end

    # A relationship has at most one date
    def relationship_dated?(owner)
      owner.relationship? &&
        (@dated_relationships.key?(owner.id) || !@db[:structured_date_label].where(:related_agents_rlshp_id => owner.id).empty?)
    end

    # Each copy the owner already has absorbs one lost date, so two identical lost dates next to one re-entered by hand restore one
    def copy?(owner, date)
      key = [owner.rel, owner.id, date.label, date.values]
      return false if @absorbed[key] >= date.copies_in(@db, owner)

      @absorbed[key] += 1
      true
    end

    def claim(owner)
      @dated_relationships[owner.id] = true if owner.relationship?
    end
  end
end
