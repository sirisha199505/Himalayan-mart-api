class App::Services::Orders < App::Services::Base
  def model; Order; end

  # Fulfilment stages, in the order an order moves through them.
  STATUSES = ['Processing', 'In Production', 'Out for Delivery', 'Delivered', 'Cancelled'].freeze

  # Payment states. 'created' and 'failed' are abandoned Razorpay attempts;
  # only 'paid' (and 'cod_pending' once collected) count as revenue.
  PAYMENT_STATUSES = %w[paid cod_pending created failed test].freeze

  def list
    return_success(filtered(base_ds).all.map(&:to_pos))
  end

  # Export honours the same filters, so "filter to Cancelled, then Export CSV"
  # returns the cancelled orders rather than the whole table.
  def export_ds
    filtered(base_ds)
  end

  def self.fields
    { save: [:code, :customer, :items, :total, :status, :date,
             :email, :phone, :address, :city, :state, :pincode,
             :amount, :currency, :payment_method, :payment_status,
             :razorpay_order_id, :razorpay_payment_id, :razorpay_signature] }
  end

  # Marking a COD order Delivered means the cash was collected on the doorstep,
  # so its payment state must stop being 'cod_pending' — otherwise a fully
  # delivered order keeps reading as unpaid in analytics and exports.
  def update(data = nil)
    data ||= data_for(:save)
    data = data.merge('payment_status' => 'paid') if cod_collected_on_delivery?(data)
    super(data)
  end

  private

  def base_ds
    model.order(Sequel.desc(:created_at))
  end

  # Unknown values are ignored rather than returning nothing, so a stale
  # bookmark or a hand-edited query string degrades to "unfiltered" instead of
  # an empty table the admin can't explain.
  def filtered(ds)
    status = qs[:status].to_s
    ds = ds.where(status: status) if STATUSES.include?(status)

    payment = qs[:payment_status].to_s
    ds = ds.where(payment_status: payment) if PAYMENT_STATUSES.include?(payment)

    if qs[:search].present?
      term = "%#{qs[:search]}%"
      ds = ds.where(Sequel.|(Sequel.ilike(:code, term), Sequel.ilike(:customer, term),
                             Sequel.ilike(:phone, term)))
    end

    ds
  end

  def cod_collected_on_delivery?(data)
    data[:status].to_s.casecmp('Delivered').zero? &&
      item.payment_method == 'cod' &&
      item.payment_status == 'cod_pending'
  end
end
