require "spec"
require "../src/garnet-ui-glfw"

it "claims a focused click once across direct UI and gameplay routes" do
  router = Garnet::UI::Router.new
  pad = Garnet::Input::Gamepad.new
  axes = StaticArray[0_f32, 0_f32, 0_f32, 0_f32, -1_f32, -1_f32]
  neutral = Garnet::Input::GamepadSample.new(0_u16, axes)
  down = Garnet::Input::GamepadSample.new(1_u16, axes)
  pad.sample(1, neutral)
  pad.sample(1, down)
  router.route_gamepad(pad)
  pad.pressed?(:a).should be_true
  button = Garnet::UI::Widgets.button
  ui = Garnet::UI::Root.new(button)
  clicks = 0
  button[Garnet::UI::Interactive].state.on(:click) { |_| clicks += 1 }
  router.present(ui.layout(100_f32, 100_f32))
  router.tab
  pad.sample(1, neutral)
  pad.sample(1, down)
  2.times { router.route_gamepad(pad) }
  clicks.should eq(1)
  pad.held?(:a).should be_false
  ui.close
  router.close
end
