class App::Services::Orders < App::Services::Base
  def model; Order; end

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

  def cod_collected_on_delivery?(data)
    data[:status].to_s.casecmp('Delivered').zero? &&
      item.payment_method == 'cod' &&
      item.payment_status == 'cod_pending'
  end
end
