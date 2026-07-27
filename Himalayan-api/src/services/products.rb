class App::Services::Products < App::Services::Base
  def model; Product; end

  def list
    return_success(filtered(model.order(Sequel.desc(:created_at))).all.map(&:to_pos))
  end

  # Public storefront dataset: active only + the same search/category filters.
  def public_ds
    filtered(model.where(active: true).order(Sequel.desc(:created_at)))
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
      :stock, :in_stock, :best_seller, :is_new,
      :images, :materials, :colors, :dimensions, :badges, :specs
    ] }
  end
end
