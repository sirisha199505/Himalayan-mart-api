Sequel.migration do
  up do
    # Customer testimonials — the homepage carousel and the /testimonials page.
    # Previously a hardcoded array in the frontend (src/data/testimonials.js),
    # so neither admin nor customers could add one.
    #
    # `approved` is the moderation gate: visitors submit with approved = false
    # and nothing reaches the storefront until an admin ticks it. Rows an admin
    # creates are approved on the way in.
    create_table(:testimonials) do
      primary_key :id
      String  :name
      String  :role          # "Homeowner", "Business Owner", …
      String  :location
      Integer :rating, default: 5
      String  :quote, text: true
      String  :email, text: true   # submitter's address, for follow-up; never shown publicly
      Boolean :video, default: false
      Boolean :approved, default: false
      Integer :sort_order, default: 0
      Boolean :active, default: true
      Integer :created_by
      Integer :updated_by
      DateTime :created_at, default: Sequel::CURRENT_TIMESTAMP
      DateTime :updated_at, default: Sequel::CURRENT_TIMESTAMP
      index :approved
    end

    # Carry over the six testimonials that were hardcoded in the frontend, so
    # the carousel keeps its content and the admin screen isn't empty on day
    # one. Approved, since they were already live on the site.
    now = Time.now
    seed = [
      { name: 'Ananya Reddy', role: 'Homeowner', location: 'Hyderabad', rating: 5, video: true,
        quote: 'The Himalaya sofa transformed our living room. The craftsmanship is genuinely ' \
               'premium and the installation team was meticulous. Luxury look, everyday comfort ' \
               '— exactly as promised.' },
      { name: 'Rajesh Kumar', role: 'Business Owner', location: 'Bengaluru', rating: 5,
        quote: 'We furnished our entire office with Himalayan Furniture Mart. Boss chairs, ' \
               'workstations, visitor seating — the quality far exceeds the price. High quality, ' \
               'Best Price, no compromise is real.' },
      { name: 'Priya Menon', role: 'Interior Designer', location: 'Chennai', rating: 5,
        quote: 'My clients keep asking where the furniture is from. Consistent finishes, ' \
               'on-time delivery and a team that actually picks up the phone.' },
      { name: 'Vikram Singh', role: 'Homeowner', location: 'Delhi NCR', rating: 5,
        quote: 'Bought a king bed and two wardrobes. Solid build, clean lines, and the ' \
               'assembly was done in a single afternoon without a scratch on the floor.' },
      { name: 'Sneha Patel', role: 'Homeowner', location: 'Mumbai', rating: 5,
        quote: 'The dining set is the centrepiece of our home now. Worth every rupee, and the ' \
               'after-sales follow-up was a genuinely pleasant surprise.' },
      { name: 'Arun Nair', role: 'Business Owner', location: 'Kochi', rating: 5,
        quote: 'Kitted out our new office in three weeks start to finish. Clear quotes, no ' \
               'hidden costs, and the ergonomic chairs have been a hit with the whole team.' }
    ]

    seed.each_with_index do |t, i|
      from(:testimonials).insert(
        t.merge(approved: true, active: true, sort_order: seed.length - i,
                created_at: now, updated_at: now)
      )
    end
  end

  down do
    drop_table(:testimonials)
  end
end
