import Foundation

/// The body of every non-2xx answer of `/m/v1` (openapi.json `ErrorBody`).
public struct APIErrorBody: Codable, Sendable, Equatable {
    public var code: APIErrorCode
    /// Italian sentence for the videomaker; never parse it.
    public var message: String

    public init(code: APIErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

/// A non-2xx answer of the regia.
///
/// `code` and `message` come from the error body; when the body is not the
/// documented shape (a proxy page, an empty body), `code` is
/// `.unknown("")`, `bodyWasErrorShape` is false and `message` is a generic
/// Italian sentence for the status. The app switches on `code` and, for an
/// unknown code, on `statusClass` (PROTOCOL.md § 9).
public struct APIError: Error, Sendable, Equatable {
    public let httpStatus: Int
    public let code: APIErrorCode
    /// Always Italian when it comes from the regia: the screen shows `sentence`.
    public let message: String
    public let bodyWasErrorShape: Bool

    public init(httpStatus: Int, code: APIErrorCode, message: String, bodyWasErrorShape: Bool = true) {
        self.httpStatus = httpStatus
        self.code = code
        self.message = message
        self.bodyWasErrorShape = bodyWasErrorShape
    }

    /// The generic meaning of the HTTP status, for codes the app does not know.
    public enum StatusClass: Sendable, Equatable {
        /// 401: open a new session (or pair again).
        case unauthorized
        /// 403
        case forbidden
        /// 404
        case notFound
        /// 409: the state on the regia does not allow it now.
        case conflict
        /// Other 4xx: the request is wrong; retrying it as it is will not help.
        case clientError
        /// 5xx: a problem on the regia; retry later.
        case serverError
        /// Anything else (not an error status).
        case other
    }

    public var statusClass: StatusClass {
        switch httpStatus {
        case 401: .unauthorized
        case 403: .forbidden
        case 404: .notFound
        case 409: .conflict
        case 400..<500: .clientError
        case 500..<600: .serverError
        default: .other
        }
    }

    /// Builds the error of a non-2xx answer from its status and raw body.
    ///
    /// The one documented answer without the error shape: a request the
    /// server's HTTP layer cannot parse gets a `text/plain` `400` before any
    /// route (PROTOCOL.md § 9), handled like `validation_error`.
    public static func from(httpStatus: Int, body: Data) -> APIError {
        if let parsed = try? ProtocolJSON.makeDecoder().decode(APIErrorBody.self, from: body),
            !parsed.message.isEmpty
        {
            return APIError(httpStatus: httpStatus, code: parsed.code, message: parsed.message)
        }
        return APIError(
            httpStatus: httpStatus,
            code: httpStatus == 400 ? .validationError : .unknown(""),
            message: genericMessage(httpStatus: httpStatus),
            bodyWasErrorShape: false
        )
    }

    /// The sentence shown when the regia's answer has no usable body.
    public static func genericMessage(httpStatus: Int) -> String {
        switch httpStatus {
        case 500..<600:
            String(localized: "La regia ha un problema (errore \(String(httpStatus))): riprova tra poco.")
        default:
            String(localized: "Risposta inattesa dalla regia (errore \(String(httpStatus))): aggiorna l'app.")
        }
    }
}

extension APIErrorCode {
    /// What the code says to the videomaker, in the phone's language; `nil`
    /// for a code this build does not know: then the regia's own sentence is
    /// shown as it came. The Italian is the regia's, word for word
    /// (`error_<code>.json` of the contract; a test compares them).
    public var sentence: String? {
        switch self {
        case .sessionExpired:
            String(localized: "La sessione è scaduta: l'app ne apre una nuova da sola.")
        case .deviceRevoked:
            String(localized: "Questo telefono è stato scollegato dalla regia: inquadra di nuovo il QR.")
        case .deviceUnknown:
            String(localized: "La regia non conosce questo telefono: inquadra il QR per collegarlo.")
        case .tokenInvalid:
            String(localized: "Accesso non valido: l'app si ricollega da sola.")
        case .signatureInvalid:
            String(localized: "La firma del telefono non è valida: inquadra di nuovo il QR.")
        case .challengeExpired:
            String(localized: "La richiesta di accesso è scaduta: l'app riprova da sola.")
        case .notAssigned:
            String(localized: "Questo telefono non è nella serata: chiedi alla regia di aggiungerlo.")
        case .pairingClosed:
            String(localized: "Il collegamento è chiuso: chiedi alla regia di mostrare un nuovo QR.")
        case .pairingInvalid:
            String(localized: "Il QR non è valido o è già stato usato: chiedi alla regia di mostrarne uno nuovo.")
        case .uploadNotFound:
            String(localized: "La regia non trova questo invio: l'app lo ricomincia.")
        case .pairingNotFound:
            String(localized: "La richiesta di collegamento non esiste più: inquadra di nuovo il QR.")
        case .notFound:
            String(localized: "Indirizzo sconosciuto alla regia: aggiorna l'app.")
        case .methodNotAllowed:
            String(localized: "Richiesta non ammessa dalla regia: aggiorna l'app.")
        case .requestTimeout:
            String(localized: "I dati hanno smesso di arrivare alla regia: l'app li rimanda.")
        case .noEventOpen:
            String(localized: "In regia non c'è una serata aperta: i video restano in coda.")
        case .eventChanged:
            String(localized: "In regia è stata aperta un'altra serata: i video restano in coda.")
        case .uploadClosed:
            String(localized: "Questo invio è già concluso o annullato.")
        case .fileTooLarge:
            String(localized: "Il video supera i 20 GB: non si può inviare.")
        case .requestTooLarge:
            String(localized: "Richiesta troppo grande per la regia: aggiorna l'app.")
        case .formatNotAllowed:
            String(localized: "Formato non accettato: si inviano solo video .mov, .mp4 e .m4v.")
        case .checksumMismatch:
            String(localized: "I dati arrivati non corrispondono all'originale: l'app li rimanda.")
        case .partOutOfRange:
            String(localized: "Pezzo non previsto per questo invio.")
        case .partSizeMismatch:
            String(localized: "Il pezzo non ha la dimensione prevista: l'app lo rimanda.")
        case .validationError:
            String(localized: "Richiesta non valida: aggiorna l'app.")
        case .internalError:
            String(localized: "Errore interno della regia: riprova tra poco.")
        case .notImplemented:
            String(localized: "Funzione non ancora disponibile in questa versione della regia.")
        case .serverBusy:
            String(localized: "La regia ha troppi collegamenti aperti: l'app riprova tra pochi secondi.")
        case .diskFull:
            String(localized: "Il disco della regia è quasi pieno: i video restano in coda.")
        case .unknown:
            nil
        }
    }
}

extension APIError {
    /// What to show for the error: our sentence for a code this build knows,
    /// else `message` as it is.
    public var sentence: String {
        (bodyWasErrorShape ? code.sentence : nil) ?? message
    }
}

extension APIError: CustomStringConvertible {
    public var description: String {
        // not translated: for the developer
        "APIError(httpStatus: \(httpStatus), code: \(code.rawValue.isEmpty ? "<none>" : code.rawValue))"
    }
}

/// Everything a call of `MobileAPIClient` can fail with.
///
/// No case carries a URL or a `URLError`: the URL path holds the
/// `pairing_id` or the `upload_id`, which must not reach a log.
public enum MobileAPIError: Error, Sendable, Equatable {
    /// The regia answered with a non-2xx status.
    case api(APIError)
    /// The server's TLS key does not match the pin from the QR: the regia
    /// regenerated its identity (or this is another machine). Scan a new QR.
    case serverIdentityMismatch
    /// No usable answer: no network, timeout, connection refused...
    case transport(URLError.Code)
    /// A 2xx answer whose body is not the documented model, or a response
    /// that is not HTTP.
    case invalidResponse(httpStatus: Int?)
    /// The caller passed a value that cannot go into a request (e.g. an id
    /// that is not base64url): nothing was sent.
    case invalidArgument(String)
}

extension MobileAPIError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .api(let error): "MobileAPIError.api(\(error))"
        case .serverIdentityMismatch: "MobileAPIError.serverIdentityMismatch"
        case .transport(let code): "MobileAPIError.transport(\(code.rawValue))"
        // not translated: for the developer
        case .invalidResponse(let status): "MobileAPIError.invalidResponse(\(status.map(String.init) ?? "not HTTP"))"
        case .invalidArgument(let what): "MobileAPIError.invalidArgument(\(what))"
        }
    }
}
