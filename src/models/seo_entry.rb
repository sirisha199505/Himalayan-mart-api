class App::Models::SeoEntry < Sequel::Model
  def validate
    super
    validates_presence [:page, :path, :title]
    validates_unique(:path)

    if path.present? && !App::Seo.valid_path?(path)
      errors.add(:path, 'is not a page on this site')
    end
  end

  # Keywords are stored as typed (comma separated) and served as an array, so
  # the admin keeps a familiar text box and consumers get something structured.
  def keyword_list
    keywords.to_s.split(',').map(&:strip).reject(&:empty?)
  end

  def to_pos
    {
      id: id,
      path: path,
      page: page,
      title: title,
      description: description,
      keywords: keywords,
      og_image: og_image,
      active: active,
      created_at: created_at,
      updated_at: updated_at
    }
  end

  # What the storefront needs: no ids, no timestamps.
  def to_public
    {
      path: path,
      title: title,
      description: description,
      keywords: keyword_list,
      og_image: og_image
    }
  end
end
