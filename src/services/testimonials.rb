class App::Services::Testimonials < App::Services::Base
  # Longest quote we'll accept from a public form. Generous for a real
  # testimonial, short enough that the field can't be used as a dumping ground.
  MAX_QUOTE = 1200
  MAX_NAME  = 120

  def model; Testimonial; end

  # Storefront list. Only approved rows, highest sort_order first, then newest.
  def public_ds
    model.
      where(active: true, approved: true).
      order(Sequel.desc(:sort_order), Sequel.desc(:created_at))
  end

  # The submitter's email is for the store's follow-up, not for the website —
  # so the public payload is an explicit whitelist rather than `to_pos`.
  def public_list
    rows = public_ds.all.map do |t|
      {
        id: t.id, name: t.name, role: t.role, location: t.location,
        rating: t.rating, quote: t.quote, video: t.video
      }
    end
    return_success(rows)
  end

  # POST /api/public/testimonials — a visitor writing their own testimonial.
  # Always lands unapproved: an admin ticks "Approved" before it goes live, so
  # the carousel can't be used to publish anything unreviewed.
  def public_create
    check_presence!(:name, :quote)

    obj = model.new(
      name:     clamp(params[:name], MAX_NAME),
      role:     clamp(params[:role], 80),
      location: clamp(params[:location], 80),
      email:    clamp(params[:email], 160),
      quote:    clamp(params[:quote], MAX_QUOTE),
      rating:   public_rating
    )
    obj.approved   = false  # moderation gate — never settable from the form
    obj.active     = true
    obj.video      = false
    obj.sort_order = 0

    save(obj) do |saved|
      # Deliberately not echoing the row back: there is nothing the storefront
      # should render yet, and the id/approved state aren't the visitor's
      # business. A plain acknowledgement keeps the contract honest.
      return_success(submitted: true, id: saved.id)
    end
  end

  # Admin create. The DB default for `approved` is false (right for public
  # submissions, wrong here) — a testimonial an admin types in is already
  # reviewed, so it goes live unless they explicitly say otherwise.
  def create
    data = data_for(:save)
    data[:approved] = true unless data.key?(:approved) || data.key?('approved')
    save(model.new(data))
  end

  def self.fields
    { save: [:name, :role, :location, :rating, :quote, :email,
             :video, :approved, :sort_order, :active] }
  end

  private

  # Anything outside 1–5 (missing, "0", "99", "abc") becomes a 5 rather than
  # failing the submission — a bad star value shouldn't lose someone's words.
  def public_rating
    n = params[:rating].to_i
    (1..5).cover?(n) ? n : 5
  end

  def clamp(value, limit)
    value.to_s.strip[0, limit]
  end
end
