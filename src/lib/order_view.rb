# The buyer-facing shape of an order, shared by the post-payment confirmation
# page and the signed-in "My Orders" tracking page. Whitelisted: gateway
# references, signatures and internal notes never appear here.
module App
  module OrderView
    module_function

    # Fulfilment stages a buyer can track, in order. Mirrors the admin's
    # Orders::STATUSES minus 'Cancelled', which ends the line instead.
    STAGES = ['Processing', 'In Production', 'Out for Delivery', 'Delivered'].freeze

    def line_items(order)
      li = order.line_items
      li = JSON.parse(li) if li.is_a?(String)
      Array(li).map { |it| it.to_h.transform_keys(&:to_s) }
    end

    # One entry per stage with done/current flags, so the UI just draws it.
    def tracking(order)
      status = order.status.to_s
      return { cancelled: true, stages: [] } if status.casecmp('Cancelled').zero?

      reached = STAGES.index { |s| s.casecmp(status).zero? } || 0
      {
        cancelled: false,
        stages: STAGES.each_with_index.map do |label, i|
          { label: label, done: i <= reached, current: i == reached }
        end
      }
    end

    def detail(order)
      {
        code: order.code, date: order.date, status: order.status,
        payment_method: order.payment_method, payment_status: order.payment_status,
        total: order.total, currency: order.currency, items: order.items,
        line_items: line_items(order),
        tracking: tracking(order),
        customer: {
          name: order.customer, phone: order.phone, email: order.email,
          address: order.address, city: order.city, state: order.state, pincode: order.pincode
        }
      }
    end
  end
end
