class App::Models::ChatConversation < Sequel::Model
  def validate
    super
    validates_presence [:session_id]
  end
end
