
class App::Services::Base
  # Indian mobile: exactly 10 digits, starting 6–9. Same rule as the storefront.
  MOBILE_RE = /\A[6-9]\d{9}\z/

  attr_reader :request

  include App::Models
  include App::Helpers

  def initialize(r)
    @request = r
  end

  def self.[](r, hash={})
    r.params.merge!(hash)
    new(r)
  end

  def json(r)
    r.to_json
  end

  def current_user
    @current_user ||= App::Helpers::CurrentUser.decoded_token
  end

  # Consider standardizing error response format
  def return_errors!(errors, code=400)
    request.halt(code, { status: 'error', data: errors })
  end

  # Consider adding validation for allowed fields
  def data_for(fn)
    allowed = a_flds[fn]
    return {} unless allowed # Add protection against missing field definitions
    
    keys = allowed[:flds].keys || []
    data = params.slice(*keys)
    allowed[:sub_flds].each do |key|
      next unless data[key].is_a?(Array) # Add protection against nil or non-array values
      data[key] = data[key].map {|d| d.slice(*allowed[:flds][key])}
    end

    store_uploaded_images(data)
  end

  # Images uploaded from the admin panel arrive as data: URLs; move them to S3
  # and keep only the link. Staff only, so public forms can't fill the bucket.
  def store_uploaded_images(data)
    return data unless current_user

    App::ImageStore.externalize(data)
  rescue App::ImageStore::Error => e
    return_errors!(e.message, 422)
  end

  def authorize!(*roles)
    # This method doesn't actually check anything - consider implementing real authorization
    true
  end

  def return_success(data, extras={})
    { status: 'success', data: data }.merge!(extras)
  end

  def return_success!(data, extras={})
    request.halt(200, { status: 'success', data: data }.merge!(extras))
  end

  # Good error handling here, but consider adding transaction support
  def save(obj, &block)
    if obj.save
      block_given? ? yield(obj) : return_success(obj.to_pos)
    else
      return_errors!(obj.errors, 400)
    end
  rescue => e
    App.logger.error(e.message)
    App.logger.error(e.backtrace)
    return_errors!(e.message, 400)
  end

  def check_presence!(*flds)
    empty = flds.select do |f|
      params&.dig(*f).blank?
    end

    if empty.present?
      errors = empty.reduce({}) do |h, f|
        key = f.is_a?(Array) ? f.join('.') : f
        h.merge!(key => "Can't be blank")
      end
      return_errors!(errors, 400)
    end
  end

  def params
    @params ||=qs[:data]
  end

  def qs
    @qs ||= r.params.with_indifferent_access
  end

  def r; request; end
  def rp; request.params; end


  # Basic Operations

  def list
    return_success(model.order(Sequel.desc(:created_at)).all.map(&:to_pos))
  end

  def get
    return_success(item.to_pos)
  end

  # --- Public (storefront) reads: active-only, no auth required ---
  # Active-only dataset, newest first. Services override to add filters.
  def public_ds
    model.where(active: true).order(Sequel.desc(:created_at))
  end

  def public_list
    return_success(public_ds.all.map(&:to_pos))
  end

  def public_get_by_slug(slug = nil)
    row = model.where(active: true, slug: slug || qs[:slug]).first
    row ? return_success(row.to_pos) : return_errors!('Not found', 404)
  end

  def create
    obj = model.new(data_for(:save))
    save(obj)
  end

  def update(data=nil)
    data ||= data_for(:save)
    item.set_fields(data, data.keys)
    save(item)
  end

  def delete
    res = item.delete
    res ? return_success(res.to_pos) : return_errors!('Unable to delete')
  rescue => e
    App.logger.error(e.message)
    App.logger.error(e.backtrace)
    return_errors!(e.message, 400)
  end

  def remove
    item.active = false
    save(item)
  end

  def item(id=rp[:id])
    @item ||= begin
      model[id] || return_errors!("No #{model.class} found with id: #{id}", 404)
    end
  end

  def add_obj
    name = r.params[:name]
    obj_id = r.params[:obj_id]
    fld = "#{name}_ids"

    obj_val = item.send(fld)

    if(obj_val)
      obj_val << obj_id
      obj_val.uniq!
    else
      item.send("#{fld}=", [obj_id])
    end
    save(item)
  end

  def remove_obj
    name = r.params[:name]
    obj_id = r.params[:obj_id]
    fld = "#{name}_ids"
    obj_val = item.send(fld)
    if(obj_val)
      item.send(fld).delete(obj_id)
    end
    save(item)
  end

  # Label/value rows — product Specifications, case-study Key Figures. A row
  # missing either half renders as a blank line in the table, so drop it. The
  # admin form already filters, but this is the boundary that has to hold: a
  # direct API call shouldn't be able to plant an empty row on a product page.
  def clean_pairs(rows)
    return [] unless rows.is_a?(Array)

    rows.filter_map do |row|
      next unless row.is_a?(Hash)

      label = (row['label'] || row[:label]).to_s.strip
      value = (row['value'] || row[:value]).to_s.strip
      next if label.empty? || value.empty?

      { 'label' => label, 'value' => value }
    end
  end

  # --- CSV export -------------------------------------------------------------
  # Reached only through the `export` permission (see Routes#guarded_crud), which
  # is why Export is a real grant in the matrix and not a client-side button that
  # dumps whatever the browser already fetched.

  # Same rows the list endpoint serves, so an export can never reveal more than
  # the screen it was launched from. Services with filtered lists override this.
  def export_ds
    model.order(Sequel.desc(:created_at))
  end

  # Credentials, session tokens and permission blobs never belong in a
  # spreadsheet, whatever table the export runs against.
  #
  # razorpay_signature is in here because it is a credential, not a reference:
  # it's the HMAC that proves a payment callback is genuine, so handing it out
  # in a CSV that anyone with `orders: export` can download would let its holder
  # forge a verified payment. The order/payment ids stay — accounts staff need
  # those to reconcile against the Razorpay dashboard.
  EXPORT_BLOCKLIST = %i[
    encoded_password password_digest current_session_id reset_token reset_sent_at
    device_uuid tokens authorization permissions created_ip updated_ip
    razorpay_signature gateway_signature
  ].freeze

  def export_columns
    model.columns - EXPORT_BLOCKLIST
  end

  def export_csv
    cols = export_columns
    csv = CSV.generate do |out|
      out << cols.map(&:to_s)
      export_ds.each { |row| out << cols.map { |c| csv_cell(row[c]) } }
    end

    name = "#{model.table_name}-#{Time.now.strftime('%Y%m%d-%H%M')}.csv"
    r.halt(200, {
      'Content-Type' => 'text/csv; charset=utf-8',
      'Content-Disposition' => %(attachment; filename="#{name}")
    }, csv)
  end

  def csv_cell(value)
    case value
    when nil          then ''
    when Array, Hash  then JSON.generate(value)
    when Time, DateTime then value.strftime('%Y-%m-%d %H:%M:%S')
    else
      # jsonb columns come back as JSONBHash/JSONBArray, which are Hash/Array
      # subclasses and so already handled above; anything else stringifies.
      value.to_s
    end
  end

  def offset
    ((qs[:page] || 1).to_i - 1) * page_size
  end

  def limit
    page_size
  end

  def page_size
    [(qs[:page_size] || 20).to_i, 300].min
  end

  def current_client_id
    App.cu.user_obj.client_id
  end

  def to_est(time)
    # "Eastern Time (US & Canada)" is the Rails time zone name for EST/EDT.
    time.in_time_zone("Eastern Time (US & Canada)")
  end

  def format_currency(amount)
    return '$0.00' if amount.nil?

    # Convert from cents to dollars
    value = amount.to_f / 100
    # Format the value to 2 decimal places
    formatted = sprintf('%.2f', value)
    integer_part, fractional_part = formatted.split('.')
    # Insert commas for thousands separators
    integer_with_commas = integer_part.reverse.scan(/\d{1,3}/).join(',').reverse
    "$#{integer_with_commas}.#{fractional_part}"
  end

  private

  def a_flds; self.class.allowed_fields; end

  def self.allowed_fields
    @allowed_fields ||= begin
      fields.with_indifferent_access.reduce({}) do |h, (action, data)|
        puts "action: #{action}"
        h.merge!(action => build_allowed_fields(data))
      end
    end.with_indifferent_access
  end

  def self.build_allowed_fields(schema, res={flds: {},  sub_flds: []})
    schema.each do |e|
      if e.is_a?(String) || e.is_a?(Symbol)
        res[:flds][e] = {}
      elsif e.is_a?(Hash)
        key, value = e.keys[0], e.values[0]
        if value.is_a?(Array)
          build_allowed_fields(value, res)
          res[:sub_flds] << key
        elsif value.is_a?(Hash)
          res[:flds].merge!(e)
        end
      end
    end
    res
  end
end