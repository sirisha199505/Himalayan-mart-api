class App::Services::CaseStudies < App::Services::Base
  def model; CaseStudy; end

  def create
    obj = model.new(with_clean_stats(data_for(:save)))
    save(obj)
  end

  def update(data = nil)
    data ||= data_for(:save)
    super(with_clean_stats(data))
  end

  def self.fields
    { save: [:slug, :title, :client, :location, :category, :cover, :summary,
             :requirement, :solution, :outcome, :challenges, :furniture_used,
             :gallery, :stats, :images] }
  end

  private

  def with_clean_stats(data)
    return data unless data.key?(:stats)

    data.merge(stats: Sequel.pg_jsonb(clean_pairs(data[:stats])))
  end
end
