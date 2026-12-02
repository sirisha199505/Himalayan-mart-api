class App::Models::Testimonial < Sequel::Model
  def validate
    super
    validates_presence [:name, :quote]
    validates_integer :rating, allow_nil: true
    return if rating.nil?

    errors.add(:rating, 'must be between 1 and 5') unless (1..5).cover?(rating.to_i)
  end
end
