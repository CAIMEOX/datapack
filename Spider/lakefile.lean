import Lake
open Lake DSL

package spider

require oria from "../../oria"
require oriaJson from "../../OriaJson"

input_file robot where
  path := "assets/robot.json"

input_file collision where
  path := "assets/collision.json"

@[default_target]
lean_lib Spider where
  needs := #[robot, collision]

lean_lib SpiderTests
