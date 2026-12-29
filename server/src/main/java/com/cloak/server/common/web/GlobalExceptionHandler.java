package com.cloak.server.common.web;

import com.cloak.server.common.config.DeliveryOutages;
import com.cloak.server.common.config.LoggableFailure;
import com.cloak.server.usecase.ConcurrentRegistrationException;
import com.cloak.server.usecase.DependencyUnavailableException;
import com.cloak.server.usecase.DeviceNotFoundException;
import com.cloak.server.usecase.UpstreamRejectedException;
import com.cloak.server.usecase.UserNotFoundException;
import jakarta.servlet.http.HttpServletRequest;
import java.util.ArrayList;
import java.util.List;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.MessageSourceResolvable;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.validation.FieldError;
import org.springframework.validation.method.ParameterErrors;
import org.springframework.validation.method.ParameterValidationResult;
import org.springframework.web.HttpMediaTypeNotSupportedException;
import org.springframework.web.HttpRequestMethodNotSupportedException;
import org.springframework.web.bind.MethodArgumentNotValidException;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import org.springframework.web.method.annotation.HandlerMethodValidationException;
import org.springframework.web.servlet.HandlerMapping;
import org.springframework.web.servlet.resource.NoResourceFoundException;

/**
 * Maps everything that reaches the dispatcher onto the standard {@link WrappedResponse} envelope
 * (keel-spring-boot:api-and-errors). Each exception gets an explicit HTTP status and a stable
 * SCREAMING_SNAKE code; messages are sanitised, stable text — never a stack trace, SQL, ciphertext,
 * or PII (root §0.6).
 *
 * <p>Auth failures (401/403) are raised in the security filter chain before the dispatcher, so they
 * never reach this advice — {@link ApiAuthenticationEntryPoint} and {@link ApiAccessDeniedHandler}
 * emit the same envelope for those.
 */
@RestControllerAdvice
@Order(Ordered.HIGHEST_PRECEDENCE)
public class GlobalExceptionHandler {

  private static final Logger log = LoggerFactory.getLogger(GlobalExceptionHandler.class);

  private static final String VALIDATION_ERROR = "VALIDATION_ERROR";

  /** Bean validation on a {@code @RequestBody} — one {@link ApiError} per offending field. */
  @ExceptionHandler(MethodArgumentNotValidException.class)
  public ResponseEntity<WrappedResponse<Void>> onMethodArgumentNotValid(
      MethodArgumentNotValidException ex, HttpServletRequest request) {
    List<ApiError> errors = new ArrayList<>();
    for (FieldError fieldError : ex.getBindingResult().getFieldErrors()) {
      errors.add(
          ApiError.field(VALIDATION_ERROR, fieldError.getDefaultMessage(), fieldError.getField()));
    }
    log.warn("Validation failed on {}: {} field error(s)", route(request), errors.size());
    return ResponseEntity.status(HttpStatus.BAD_REQUEST).body(WrappedResponse.error(errors));
  }

  /** Bean validation on method parameters (path/query/header) — one {@link ApiError} per result. */
  @ExceptionHandler(HandlerMethodValidationException.class)
  public ResponseEntity<WrappedResponse<Void>> onHandlerMethodValidation(
      HandlerMethodValidationException ex, HttpServletRequest request) {
    List<ApiError> errors = new ArrayList<>();
    for (ParameterValidationResult result : ex.getParameterValidationResults()) {
      if (result instanceof ParameterErrors parameterErrors) {
        for (FieldError fieldError : parameterErrors.getFieldErrors()) {
          errors.add(
              ApiError.field(
                  VALIDATION_ERROR, fieldError.getDefaultMessage(), fieldError.getField()));
        }
      } else {
        String field = result.getMethodParameter().getParameterName();
        for (MessageSourceResolvable error : result.getResolvableErrors()) {
          errors.add(ApiError.field(VALIDATION_ERROR, error.getDefaultMessage(), field));
        }
      }
    }
    log.warn("Validation failed on {}: {} parameter error(s)", route(request), errors.size());
    return ResponseEntity.status(HttpStatus.BAD_REQUEST).body(WrappedResponse.error(errors));
  }

  /** Unparseable request body — generic message, never the parser internals. */
  @ExceptionHandler(HttpMessageNotReadableException.class)
  public ResponseEntity<WrappedResponse<Void>> onNotReadable(
      HttpMessageNotReadableException ex, HttpServletRequest request) {
    log.warn("Malformed request body on {}", route(request));
    return ResponseEntity.status(HttpStatus.BAD_REQUEST)
        .body(
            WrappedResponse.error(
                ApiError.of("MALFORMED_REQUEST", "The request body could not be read.")));
  }

  /** No handler / static resource matched the path. */
  @ExceptionHandler(NoResourceFoundException.class)
  public ResponseEntity<WrappedResponse<Void>> onNoResource(
      NoResourceFoundException ex, HttpServletRequest request) {
    log.warn("No route matches a {} request", request.getMethod());
    return ResponseEntity.status(HttpStatus.NOT_FOUND)
        .body(
            WrappedResponse.error(
                ApiError.of("NOT_FOUND", "The requested resource was not found.")));
  }

  /** HTTP method not supported by the matched handler. */
  @ExceptionHandler(HttpRequestMethodNotSupportedException.class)
  public ResponseEntity<WrappedResponse<Void>> onMethodNotSupported(
      HttpRequestMethodNotSupportedException ex, HttpServletRequest request) {
    log.warn("Method not allowed on {}", route(request));
    return ResponseEntity.status(HttpStatus.METHOD_NOT_ALLOWED)
        .body(
            WrappedResponse.error(
                ApiError.of(
                    "METHOD_NOT_ALLOWED", "The HTTP method is not allowed for this resource.")));
  }

  /** Request media type not supported by the matched handler. */
  @ExceptionHandler(HttpMediaTypeNotSupportedException.class)
  public ResponseEntity<WrappedResponse<Void>> onMediaTypeNotSupported(
      HttpMediaTypeNotSupportedException ex, HttpServletRequest request) {
    log.warn("Unsupported media type on {}", route(request));
    return ResponseEntity.status(HttpStatus.UNSUPPORTED_MEDIA_TYPE)
        .body(
            WrappedResponse.error(
                ApiError.of("UNSUPPORTED_MEDIA_TYPE", "The request media type is not supported.")));
  }

  /**
   * No device is registered for the requested owner sub — map to 404. The safe static message never
   * includes the sub (privacy: no PII on the wire, root CLAUDE.md §0.6).
   */
  @ExceptionHandler(DeviceNotFoundException.class)
  public ResponseEntity<WrappedResponse<Void>> onDeviceNotFound(
      DeviceNotFoundException ex, HttpServletRequest request) {
    log.warn("Device not found for {}", route(request));
    return ResponseEntity.status(HttpStatus.NOT_FOUND)
        .body(WrappedResponse.error(ApiError.of("NOT_FOUND", "Device not found.")));
  }

  /** Two bundles for one device at the same moment: this one was not stored — map to 409. */
  @ExceptionHandler(ConcurrentRegistrationException.class)
  public ResponseEntity<WrappedResponse<Void>> onConcurrentRegistration(
      ConcurrentRegistrationException ex, HttpServletRequest request) {
    log.warn("Concurrent registration of one device on {}", route(request));
    return ResponseEntity.status(HttpStatus.CONFLICT)
        .body(
            WrappedResponse.error(
                ApiError.of(
                    "CONFLICT",
                    "Another registration of this device was in progress. Please try again.")));
  }

  /**
   * No user matches the exact handle — map to 404. The safe static message never includes the
   * handle (privacy: no PII on the wire, root CLAUDE.md §0.6).
   */
  @ExceptionHandler(UserNotFoundException.class)
  public ResponseEntity<WrappedResponse<Void>> onUserNotFound(
      UserNotFoundException ex, HttpServletRequest request) {
    log.warn("User not found for {}", route(request));
    return ResponseEntity.status(HttpStatus.NOT_FOUND)
        .body(WrappedResponse.error(ApiError.of("NOT_FOUND", "User not found.")));
  }

  /**
   * A downstream dependency is unreachable (retries exhausted or circuit breaker open) — map to
   * 503. The message never includes the upstream response body (privacy: root CLAUDE.md §0.6).
   */
  @ExceptionHandler(DependencyUnavailableException.class)
  public ResponseEntity<WrappedResponse<Void>> onDependencyUnavailable(
      DependencyUnavailableException ex, HttpServletRequest request) {
    log.warn("Upstream dependency unavailable on {}: {}", route(request), ex.getMessage());
    return dependencyUnavailable();
  }

  private static ResponseEntity<WrappedResponse<Void>> dependencyUnavailable() {
    return ResponseEntity.status(HttpStatus.SERVICE_UNAVAILABLE)
        .body(
            WrappedResponse.error(
                ApiError.of(
                    "DEPENDENCY_UNAVAILABLE",
                    "A required service is temporarily unavailable. Please try again.")));
  }

  /**
   * A downstream dependency returned a definitive 4xx (our request/credentials are wrong) — map to
   * 502. Only the safe static message is logged; the cause (which may embed the upstream response
   * body) is never logged or returned (privacy: root CLAUDE.md §0.6).
   */
  @ExceptionHandler(UpstreamRejectedException.class)
  public ResponseEntity<WrappedResponse<Void>> onUpstreamRejected(
      UpstreamRejectedException ex, HttpServletRequest request) {
    log.warn("Upstream dependency rejected request on {}: {}", route(request), ex.getMessage());
    return ResponseEntity.status(HttpStatus.BAD_GATEWAY)
        .body(
            WrappedResponse.error(
                ApiError.of(
                    "UPSTREAM_REJECTED", "A required service could not process the request.")));
  }

  /** Domain structural validation failure — e.g. bad key length, duplicate prekey ids. */
  @ExceptionHandler(IllegalArgumentException.class)
  public ResponseEntity<WrappedResponse<Void>> onIllegalArgument(
      IllegalArgumentException ex, HttpServletRequest request) {
    log.warn("Invalid argument on {}: {}", route(request), ex.getMessage());
    String msg = ex.getMessage() != null ? ex.getMessage() : "Invalid request.";
    return ResponseEntity.status(HttpStatus.BAD_REQUEST)
        .body(WrappedResponse.error(ApiError.of("INVALID_REQUEST", msg)));
  }

  /**
   * Catch-all — never leak the cause; log the stack trace server-side only. A database that cannot
   * answer for now is no surprise: 503, and one line in the log for each request, with no stack
   * trace.
   */
  @ExceptionHandler(Exception.class)
  public ResponseEntity<WrappedResponse<Void>> onUnexpected(
      Exception ex, HttpServletRequest request) {
    if (DeliveryOutages.isOutage(ex)) {
      log.warn("Database unavailable on {}: {}", route(request), LoggableFailure.describe(ex));
      return dependencyUnavailable();
    }
    log.error("Unexpected error on {}", route(request), ex);
    return ResponseEntity.status(HttpStatus.INTERNAL_SERVER_ERROR)
        .body(
            WrappedResponse.error(ApiError.of("INTERNAL_ERROR", "An unexpected error occurred.")));
  }

  /**
   * The method and the route's pattern, such as {@code GET /v1/keys/{sub}}: the path itself is the
   * client's, and can hold a sub. Spring has no pattern when no route takes the request.
   */
  private static String route(HttpServletRequest request) {
    Object pattern = request.getAttribute(HandlerMapping.BEST_MATCHING_PATTERN_ATTRIBUTE);
    return request.getMethod() + " " + (pattern == null ? "(no route)" : pattern);
  }
}
