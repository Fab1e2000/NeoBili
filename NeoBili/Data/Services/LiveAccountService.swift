import NeoBiliDomain
import Foundation

extension AccountService {
    public static func live(client: APIClient) -> Self {
        Self(myProfileOperation: client.myProfile)
    }
}
