class App::Services::Analytics < App::Services::Base
  # Payment states that mean the money will never arrive: the buyer opened the
  # Razorpay flow but never finished it ('created'), or the gateway call /
  # signature check failed ('failed'). Those rows are abandoned checkout
  # attempts — they keep the `status` column default ('Processing'), so without
  # this filter they masquerade as live orders and inflate revenue.
  # 'paid' (online) and 'cod_pending' (cash on delivery) are collectable.
  UNPAID_PAYMENT_STATES = %w[created failed].freeze

  # Read-only dashboard/analytics figures computed from live data.
  #
  # Revenue model (all figures in rupees, from orders.total):
  #   revenue           net booked  = collectable orders, cancelled deducted
  #   revenue_delivered realised    = collectable + Delivered
  #   revenue_pipeline  outstanding = collectable, not cancelled, not delivered
  #   revenue_cancelled deducted    = every Cancelled order (never in `revenue`)
  #   revenue_unpaid    excluded    = abandoned/failed checkout attempts
  # Invariant: revenue == revenue_delivered + revenue_pipeline
  def summary
    return_success({
      products:   Product.count,
      categories: Category.count,
      gallery:    GalleryItem.count,
      blogs:      BlogPost.count,
      case_studies: CaseStudy.count,
      stories:    Story.count,
      faqs:       Faq.count,
      leads:      Lead.count,
      orders:     Order.count,
      customers:  Customer.count,

      revenue:            total_of(booked),
      revenue_delivered:  total_of(delivered),
      revenue_pipeline:   total_of(pipeline),
      revenue_cancelled:  total_of(cancelled),
      revenue_unpaid:     total_of(unpaid),

      orders_valid:     countable.count,
      orders_booked:    booked.count,
      orders_delivered: delivered.count,
      orders_pipeline:  pipeline.count,
      orders_cancelled: cancelled.count,
      orders_unpaid:    unpaid.count,

      leads_by_status: Lead.group_and_count(:status).all.map { |r| { status: r[:status], count: r[:count] } }
    })
  end

  private

  def total_of(ds)
    ds.sum(:total) || 0
  end

  # Orders that represent real money: anything except an abandoned or failed
  # online payment. NULL payment_status (pre-checkout / seeded rows) counts —
  # a bare `exclude` would silently drop those, since `NULL NOT IN (…)` is NULL.
  def countable
    @countable ||= Order.exclude(payment_status: UNPAID_PAYMENT_STATES).
                     or(payment_status: nil)
  end

  def unpaid
    @unpaid ||= Order.where(payment_status: UNPAID_PAYMENT_STATES)
  end

  # Status is free text in the DB, so match case-insensitively: a row stored as
  # 'cancelled' must still be deducted from revenue.
  def status_is(status)
    { Sequel.function(:lower, :status) => status.downcase }
  end

  def cancelled
    @cancelled ||= Order.where(status_is('Cancelled'))
  end

  def delivered
    @delivered ||= countable.where(status_is('Delivered'))
  end

  def booked
    @booked ||= countable.exclude(status_is('Cancelled'))
  end

  def pipeline
    @pipeline ||= booked.exclude(status_is('Delivered'))
  end
end
