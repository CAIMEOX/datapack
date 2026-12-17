module

public import Spider.Controls
meta import Spider.Controls

namespace Spider

@[datapack_spec]
public def game : Oria.Datapack.Spec := Oria.Datapack.build {
    ns := "spider", description := "Oria · Procedural walkers" } do
  Terrain.register
  Contact.register
  IK.register
  Gait.register
  Body.register
  Pilot.register
  Render.register
  Scene.register
  Controls.register
  Learning.register

end Spider
