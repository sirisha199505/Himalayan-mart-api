class App::Services::Roles < App::Services::Base
  def model; Role; end

  # The module/action catalogue the admin console renders its checkbox matrix
  # from. Served rather than duplicated in the frontend so adding a module is a
  # one-line change in lib/permissions.rb and both ends pick it up.
  def catalog
    return_success(App::Permissions.catalog)
  end

  def list
    ds = model.order(Sequel.desc(:full_access), :id)
    ds = ds.where(Sequel.ilike(:name, "%#{qs[:search]}%")) if qs[:search].present?
    return_success(ds.all.map(&:to_pos))
  end

  def get
    return_success(item.to_pos)
  end

  def create
    data = data_for(:save)
    check_presence!(:name)

    role = model.new(
      name:        data[:name].to_s.strip,
      slug:        slug_for(data),
      description: data[:description],
      active:      data[:active].nil? ? true : truthy?(data[:active])
    )
    role.permissions_map = params[:permissions]
    # `full_access` and `system` are deliberately not settable over the API.
    # Full access is what makes the restricted modules (users, roles, settings)
    # reachable, so it stays the property of the two built-in roles only —
    # otherwise "configure permissions" would quietly become "grant yourself a
    # second Super Admin". `system` marks those built-ins as undeletable.
    role.full_access = false
    role[:system]    = false

    save(role) { |rec| return_success(rec.to_pos) }
  end

  def update
    role = item
    data = data_for(:save)

    if role[:system]
      # Built-in roles can be re-permissioned and renamed, but their slug is
      # what code and seeds refer to, so it is frozen.
      if data[:slug].present? && data[:slug].to_s != role.slug
        return_errors!('The slug of a built-in role cannot be changed.', 422)
      end
    elsif data[:slug].present?
      role.slug = normalize_slug(data[:slug])
    end

    role.name        = data[:name].to_s.strip if data[:name].present?
    role.description = data[:description]     if data.key?(:description)

    if params.key?(:permissions)
      if role.full_access
        # Super Admin and Admin hold everything by definition; accepting a map
        # for them would show an editable matrix that silently does nothing.
        return_errors!("#{role.name} has full access to every module — its permissions can't be narrowed.", 422)
      end
      role.permissions_map = params[:permissions]
    end

    if data.key?(:active)
      active = truthy?(data[:active])
      if !active && role.full_access
        return_errors!('A full-access role cannot be deactivated.', 422)
      end
      if !active && role.user_count.positive?
        return_errors!("#{role.user_count} user(s) still hold this role. Reassign them before deactivating it.", 422)
      end
      role.active = active
    end

    save(role) { |rec| return_success(rec.to_pos) }
  end

  def delete
    role = item

    if role[:system]
      return_errors!("#{role.name} is a built-in role and can't be deleted. Deactivate it instead.", 422)
    end

    count = role.user_count
    if count.positive?
      return_errors!("#{count} user(s) still hold this role. Reassign them before deleting it.", 422)
    end

    role.destroy
    return_success(role.to_pos)
  end

  private

  def truthy?(value)
    ![false, 'false', 'f', 0, '0', 'no', nil].include?(value)
  end

  def normalize_slug(value)
    value.to_s.strip.downcase.gsub(/[^a-z0-9]+/, '_').gsub(/\A_+|_+\z/, '')
  end

  def slug_for(data)
    base = data[:slug].present? ? data[:slug] : data[:name]
    slug = normalize_slug(base)
    return slug if slug.empty? || model.where(slug: slug).empty?

    # A second "Regional Manager" shouldn't fail on a unique-index error the
    # admin can do nothing about — suffix it instead.
    n = 2
    n += 1 while model.where(slug: "#{slug}_#{n}").any?
    "#{slug}_#{n}"
  end

  def self.fields
    { save: [:name, :slug, :description, :active] }
  end
end
