import SiloPlatform.Types
import MediaGuest.CameraSensorGuest
import MediaGuest.CameraDebayerGuest

/-! Freestanding EL1 Entrypoint for `MediaGuest`. -/

namespace MediaGuest

@[export silo_guest_media_main]
def guestMediaMain (sharedBase guestBase guestLimit : UInt64) : BaseIO UInt64 := do
  let ok ← CameraDebayerGuest.selfTestMediaGuest sharedBase guestBase guestLimit
  return if ok then 0 else 1

end MediaGuest
