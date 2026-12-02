class App::Services::Seos < App::Services::Base
  def model; SeoEntry; end

  def list
    return_success(model.order(:path).all.map(&:to_pos))
  end

  def get
    return_success(item.to_pos)
  end

  # The list of editable pages, for the admin's Page dropdown. Served rather
  # than duplicated in the frontend so both ends agree on what a valid page is.
  def pages
    taken = model.exclude(path: nil).select_hash(:path, :id)
    return_success(
      App::Seo.catalog.map { |p| p.merge(configured: taken.key?(p[:path])) }
    )
  end

  def create
    data = data_for(:save)
    entry = model.new(normalize(data))
    save(entry) { |e| return_success(e.to_pos) }
  end

  def update(data = nil)
    data ||= data_for(:save)
    data = normalize(data, current: item)
    item.set_fields(data, data.keys)
    save(item) { |e| return_success(e.to_pos) }
  end

  # --- storefront -------------------------------------------------------------
  # Every active entry in one payload. It's a handful of rows, and the
  # storefront caches the response, so one request serves every page rather
  # than each page making its own.
  def public_list
    return_success(model.where(active: true).exclude(path: nil).order(:path).all.map(&:to_public))
  end

  def self.fields
    { save: [:path, :page, :title, :description, :keywords, :og_image, :active] }
  end

  private

  # `page` is only a label, so derive it from the chosen path instead of asking
  # the admin to keep two fields in step. Blank strings become nil so a cleared
  # optional field doesn't get stored as "".
  def normalize(data, current: nil)
    out = data.dup
    path = out[:path].presence || current&.path
    out[:path] = path
    out[:page] = App::Seo.label_for(path) || out[:page].presence || path

    %i[description keywords og_image].each do |key|
      out[key] = out[key].presence if out.key?(key)
    end

    out
  end
end
