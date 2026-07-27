class App::Models::Role < Sequel::Model
  SUPER_ADMIN_ID = 1
  ADMIN_ID       = 2

  def validate
    super
    validates_presence [:name, :slug]
    validates_unique(:slug)
    validates_format(/\A[a-z][a-z0-9_]*\z/, :slug,
      message: 'must be lowercase letters, numbers and underscores')
  end

  # jsonb comes back as a JSONBHash (a Hash subclass) but can also be nil on a
  # row written before the default applied — normalise to a plain
  # { 'module' => ['action', …] } hash of strings either way.
  def permissions_map
    self.class.normalize(self[:permissions])
  end

  def permissions_map=(map)
    self[:permissions] = Sequel.pg_jsonb(App::Permissions.sanitize(map))
  end

  def self.normalize(raw)
    raw = raw.to_h if raw.respond_to?(:to_h) && !raw.is_a?(Hash)
    return {} unless raw.is_a?(Hash)

    raw.each_with_object({}) do |(key, actions), out|
      out[key.to_s] = Array(actions).map(&:to_s)
    end
  end

  # Full-access roles (Super Admin and Admin) are allowed every module
  # including the restricted ones; everyone else is limited to what the map
  # grants, and can never reach a restricted module however the map is written.
  def allows?(mod, action)
    return true if full_access
    return false unless active
    return false if App::Permissions.restricted?(mod)

    permissions_map.fetch(mod.to_s, []).include?(action.to_s)
  end

  def super_admin?; id == SUPER_ADMIN_ID; end
  def admin?;       id == ADMIN_ID; end

  # Number of staff accounts currently holding this role — the roles service
  # refuses to delete a role that is still in use.
  def user_count
    App::Models::User.where(role: id).count
  end

  def to_pos
    {
      id: id,
      slug: slug,
      name: name,
      description: description,
      full_access: full_access,
      system: self[:system],
      active: active,
      permissions: full_access ? App::Permissions.full_map : permissions_map,
      user_count: user_count,
      created_at: created_at,
      updated_at: updated_at
    }
  end
end
