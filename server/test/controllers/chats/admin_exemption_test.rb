require "test_helper"

class Chats::AdminExemptionTest < ActionController::TestCase
  tests UsersAdmin::AdminController

  setup do
    @routes = Trestle::Engine.routes
    @user = users(:curator)
  end

  test "a curator cannot change the exemption through the admin endpoint" do
    session[:user_id] = @user.id
    patch :update, params: { id: @user.id, user: { chat_rate_limit_exempt: true } }
    assert_redirected_to "/"
    refute @user.reload.chat_rate_limit_exempt?
  end

  test "an administrator can change the exemption" do
    admin = users(:editor)
    admin.update!(role: :admin)
    session[:user_id] = admin.id
    patch :update, params: { id: @user.id, user: { chat_rate_limit_exempt: true } }
    assert_response :redirect
    assert @user.reload.chat_rate_limit_exempt?
  end
end
