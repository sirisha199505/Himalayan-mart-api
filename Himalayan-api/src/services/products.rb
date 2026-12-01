class App::Services::Products < App::Services::Base
  def model; Product; end

  def list
    return_success(filtered(model.order(Sequel.desc(:created_at))).all.map(&:to_pos))
  end

  # Public storefront dataset: on-store, priced products only (the shop is
  # buy-online, so an unpriced product has nothing to offer) + the same
  # search/category filters.
  def public_ds
    filtered(storefront.order(Sequel.desc(:created_at)))
  end

  def public_get_by_slug(slug)
    row = storefront.first(slug: slug)
    row ? return_success(row.to_pos) : return_errors!('Not found', 404)
  end

  def create
    obj = model.new(with_clean_specs(data_for(:save)))
    save(obj)
  end

  def update(data = nil)
    data ||= data_for(:save)
    super(with_clean_specs(data))
  end

  private

  def storefront
    model.where(active: true).where { price > 0 }
  end

  def with_clean_specs(data)
    return data unless data.key?(:specs)

    data.merge(specs: Sequel.pg_jsonb(clean_pairs(data[:specs])))
  end

  def filtered(ds)
    ds = ds.where(Sequel.ilike(:name, "%#{qs[:search]}%")) if qs[:search].present?
    ds = ds.where(category: qs[:category]) if qs[:category].present?
    ds
  end

  def self.fields
    { save: [
      :slug, :name, :category, :price, :mrp, :rating, :reviews,
      :short_description, :description, :warranty, :seating, :weight,
      :stock, :in_stock, :best_seller, :is_new, :active,
      :images, :materials, :colors, :dimensions, :badges, :specs
    ] }
  end
end
