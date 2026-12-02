# Stock control, separated from the catalogue.
#
# Inventory reads and writes the products table, but "may adjust stock" and
# "may edit the catalogue" are different jobs — a Warehouse Manager holds the
# first and not the second. Giving inventory its own endpoints makes the
# `inventory` permission enforceable on its own, and confines its writes to the
# two stock fields so an inventory-only account can't reprice the catalogue.
class App::Services::Inventory < App::Services::Base
  def model; Product; end

  COLUMNS = %i[id name slug category stock in_stock price updated_at].freeze

  def list
    return_success(scoped.select(*COLUMNS).all.map { |p| p.to_pos.slice(*COLUMNS.map(&:to_s)) })
  end

  def update
    product = item
    product.stock = [data_stock, 0].max
    # Units drive the storefront's in-stock flag; an explicit value wins when
    # one is sent (a product can be flagged out of stock while units remain).
    product.in_stock = params.key?(:in_stock) ? truthy?(params[:in_stock]) : product.stock.positive?

    save(product) { |p| return_success(p.to_pos.slice(*COLUMNS.map(&:to_s))) }
  end

  def export_ds
    scoped.select(*COLUMNS)
  end

  def export_columns
    COLUMNS
  end

  private

  def scoped
    ds = model.order(Sequel.asc(:name))
    ds = ds.where(Sequel.ilike(:name, "%#{qs[:search]}%")) if qs[:search].present?
    ds = ds.where(category: qs[:category]) if qs[:category].present?
    ds
  end

  def data_stock
    return item.stock.to_i unless params.key?(:stock)

    params[:stock].to_i
  end

  def truthy?(value)
    ![false, 'false', 'f', 0, '0', 'no', nil].include?(value)
  end

  def self.fields
    { save: [:stock, :in_stock] }
  end
end
