package com.cloak.server.common.web;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.usecase.ConcurrentRegistrationException;
import com.cloak.server.usecase.DependencyUnavailableException;
import com.cloak.server.usecase.DeviceNotFoundException;
import com.cloak.server.usecase.UpstreamRejectedException;
import com.cloak.server.usecase.UserNotFoundException;
import java.lang.reflect.Method;
import java.sql.SQLException;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.context.support.DefaultMessageSourceResolvable;
import org.springframework.core.MethodParameter;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.mock.http.MockHttpInputMessage;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.transaction.CannotCreateTransactionException;
import org.springframework.validation.BeanPropertyBindingResult;
import org.springframework.validation.FieldError;
import org.springframework.validation.method.MethodValidationResult;
import org.springframework.validation.method.ParameterErrors;
import org.springframework.validation.method.ParameterValidationResult;
import org.springframework.web.HttpMediaTypeNotSupportedException;
import org.springframework.web.HttpRequestMethodNotSupportedException;
import org.springframework.web.bind.MethodArgumentNotValidException;
import org.springframework.web.method.annotation.HandlerMethodValidationException;
import org.springframework.web.servlet.HandlerMapping;
import org.springframework.web.servlet.resource.NoResourceFoundException;

@ExtendWith(OutputCaptureExtension.class)
class GlobalExceptionHandlerTest {

  private static final String SUB = "2f6b1c1e-sub-of-somebody";

  private final GlobalExceptionHandler handler = new GlobalExceptionHandler();
  private final MockHttpServletRequest request =
      new MockHttpServletRequest("GET", "/v1/keys/" + SUB);

  @BeforeEach
  void matchTheRoute() {
    request.setAttribute(HandlerMapping.BEST_MATCHING_PATTERN_ATTRIBUTE, "/v1/keys/{sub}");
  }

  /** For every handler tested here: the path can hold a sub, so only the route is logged. */
  @AfterEach
  void logNamesNobody(CapturedOutput output) {
    assertThat(output.getAll()).contains("GlobalExceptionHandler").doesNotContain(SUB);
  }

  // A target with a validated method, used to synthesise MethodParameter / validation results.
  @SuppressWarnings("unused")
  private void sample(String first, String second) {}

  private MethodParameter methodParameter(int index) throws Exception {
    Method method = getClass().getDeclaredMethod("sample", String.class, String.class);
    MethodParameter parameter = new MethodParameter(method, index);
    parameter.initParameterNameDiscovery(
        new org.springframework.core.DefaultParameterNameDiscoverer());
    return parameter;
  }

  @Test
  @Tag("spec:platform/invalid-field-is-reported-per-field")
  void methodArgumentNotValid_returns400_oneErrorPerField() throws Exception {
    BeanPropertyBindingResult binding = new BeanPropertyBindingResult(new Object(), "body");
    binding.addError(
        new FieldError(
            "body", "toSub", null, false, new String[] {"NotBlank"}, null, "must not be blank"));
    binding.addError(
        new FieldError(
            "body", "ciphertext", null, false, new String[] {"NotNull"}, null, "must not be null"));
    MethodArgumentNotValidException ex =
        new MethodArgumentNotValidException(methodParameter(0), binding);

    ResponseEntity<WrappedResponse<Void>> response = handler.onMethodArgumentNotValid(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);
    List<ApiError> errors = response.getBody().errors();
    assertThat(errors).hasSize(2);
    assertThat(errors).allMatch(e -> e.code().equals("VALIDATION_ERROR"));
    assertThat(errors).extracting(ApiError::field).containsExactlyInAnyOrder("toSub", "ciphertext");
  }

  @Test
  void handlerMethodValidation_returns400_validationError() throws Exception {
    ParameterValidationResult result =
        new ParameterValidationResult(
            methodParameter(0),
            "bad",
            List.of(new DefaultMessageSourceResolvable(new String[] {"Size"}, "size mismatch")),
            null,
            null,
            null,
            (msr, type) -> {
              throw new IllegalArgumentException();
            });
    HandlerMethodValidationException ex =
        new HandlerMethodValidationException(
            MethodValidationResult.create(
                this,
                getClass().getDeclaredMethod("sample", String.class, String.class),
                List.of(result)));

    ResponseEntity<WrappedResponse<Void>> response = handler.onHandlerMethodValidation(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);
    List<ApiError> errors = response.getBody().errors();
    assertThat(errors).hasSize(1);
    assertThat(errors.get(0).code()).isEqualTo("VALIDATION_ERROR");
    assertThat(errors.get(0).field()).isEqualTo("first");
    assertThat(errors.get(0).message()).isEqualTo("size mismatch");
  }

  @Test
  void handlerMethodValidation_withFieldErrors_usesFieldName() throws Exception {
    BeanPropertyBindingResult binding = new BeanPropertyBindingResult(new Object(), "arg");
    binding.addError(
        new FieldError(
            "arg", "toSub", null, false, new String[] {"NotBlank"}, null, "must not be blank"));
    ParameterErrors parameterErrors =
        new ParameterErrors(methodParameter(0), "bad", binding, null, null, null);
    HandlerMethodValidationException ex =
        new HandlerMethodValidationException(
            MethodValidationResult.create(
                this,
                getClass().getDeclaredMethod("sample", String.class, String.class),
                List.of(parameterErrors)));

    ResponseEntity<WrappedResponse<Void>> response = handler.onHandlerMethodValidation(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);
    ApiError error = response.getBody().errors().get(0);
    assertThat(error.code()).isEqualTo("VALIDATION_ERROR");
    assertThat(error.field()).isEqualTo("toSub");
    assertThat(error.message()).isEqualTo("must not be blank");
  }

  @Test
  @Tag("spec:platform/malformed-body-is-rejected")
  void malformedBody_returns400_malformedRequest() {
    HttpMessageNotReadableException ex =
        new HttpMessageNotReadableException(
            "JSON parse error at line 3 column 7", new MockHttpInputMessage(new byte[0]));

    ResponseEntity<WrappedResponse<Void>> response = handler.onNotReadable(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);
    ApiError error = response.getBody().errors().get(0);
    assertThat(error.code()).isEqualTo("MALFORMED_REQUEST");
    assertThat(error.message()).doesNotContain("line 3");
  }

  @Test
  void unknownPath_returns404_notFound() throws Exception {
    NoResourceFoundException ex =
        new NoResourceFoundException(
            org.springframework.http.HttpMethod.GET, "/v1/nope", "v1/nope");

    ResponseEntity<WrappedResponse<Void>> response = handler.onNoResource(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.NOT_FOUND);
    assertThat(response.getBody().errors().get(0).code()).isEqualTo("NOT_FOUND");
  }

  @Test
  @Tag("spec:platform/unsupported-method-is-rejected")
  void unsupportedMethod_returns405_methodNotAllowed() {
    HttpRequestMethodNotSupportedException ex =
        new HttpRequestMethodNotSupportedException("DELETE");

    ResponseEntity<WrappedResponse<Void>> response = handler.onMethodNotSupported(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.METHOD_NOT_ALLOWED);
    assertThat(response.getBody().errors().get(0).code()).isEqualTo("METHOD_NOT_ALLOWED");
  }

  @Test
  void unsupportedMediaType_returns415_unsupportedMediaType() {
    HttpMediaTypeNotSupportedException ex =
        new HttpMediaTypeNotSupportedException(
            MediaType.TEXT_PLAIN, List.of(MediaType.APPLICATION_JSON));

    ResponseEntity<WrappedResponse<Void>> response = handler.onMediaTypeNotSupported(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.UNSUPPORTED_MEDIA_TYPE);
    assertThat(response.getBody().errors().get(0).code()).isEqualTo("UNSUPPORTED_MEDIA_TYPE");
  }

  @Test
  void illegalArgument_returns400_invalidRequest() {
    IllegalArgumentException ex = new IllegalArgumentException("identityKey must be 33 bytes");

    ResponseEntity<WrappedResponse<Void>> response = handler.onIllegalArgument(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);
    ApiError error = response.getBody().errors().get(0);
    assertThat(error.code()).isEqualTo("INVALID_REQUEST");
    assertThat(error.message()).isEqualTo("identityKey must be 33 bytes");
  }

  @Test
  void illegalArgument_withNullMessage_returns400_fallbackMessage() {
    IllegalArgumentException ex = new IllegalArgumentException((String) null);

    ResponseEntity<WrappedResponse<Void>> response = handler.onIllegalArgument(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);
    assertThat(response.getBody().errors().get(0).code()).isEqualTo("INVALID_REQUEST");
    assertThat(response.getBody().errors().get(0).message()).isEqualTo("Invalid request.");
  }

  @Test
  void deviceNotFound_returns404_notFoundCode_noSubInBody() {
    DeviceNotFoundException ex = new DeviceNotFoundException();

    ResponseEntity<WrappedResponse<Void>> response = handler.onDeviceNotFound(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.NOT_FOUND);
    ApiError error = response.getBody().errors().get(0);
    assertThat(error.code()).isEqualTo("NOT_FOUND");
    assertThat(error.message()).isEqualTo("Device not found.");
    // Sub must never appear in the wire response (privacy: root CLAUDE.md §0.6).
    assertThat(error.message()).doesNotContain("sub");
  }

  @Test
  void concurrentRegistration_returns409_conflict() {
    ConcurrentRegistrationException ex = new ConcurrentRegistrationException();

    ResponseEntity<WrappedResponse<Void>> response = handler.onConcurrentRegistration(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.CONFLICT);
    assertThat(response.getBody().data()).isNull();
    assertThat(response.getBody().errors())
        .containsExactly(
            ApiError.of(
                "CONFLICT",
                "Another registration of this device was in progress. Please try again."));
  }

  @Test
  void userNotFound_returns404_notFoundCode_noHandleInBody() {
    UserNotFoundException ex = new UserNotFoundException();

    ResponseEntity<WrappedResponse<Void>> response = handler.onUserNotFound(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.NOT_FOUND);
    ApiError error = response.getBody().errors().get(0);
    assertThat(error.code()).isEqualTo("NOT_FOUND");
    assertThat(error.message()).isEqualTo("User not found.");
    // Handle must never appear in the wire response (privacy: root CLAUDE.md §0.6).
    assertThat(error.message()).doesNotContain("@");
    assertThat(error.message()).doesNotContain("bob");
  }

  @Test
  @Tag("spec:platform/unexpected-failure-hides-its-details")
  void unexpectedException_returns500_safeGenericMessage() {
    RuntimeException cause = new RuntimeException("SELECT secret FROM users; ciphertext-leak");

    ResponseEntity<WrappedResponse<Void>> response = handler.onUnexpected(cause, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.INTERNAL_SERVER_ERROR);
    ApiError error = response.getBody().errors().get(0);
    assertThat(error.code()).isEqualTo("INTERNAL_ERROR");
    assertThat(error.message()).isEqualTo("An unexpected error occurred.");
    assertThat(error.message()).doesNotContain("SELECT");
    assertThat(error.message()).doesNotContain("ciphertext-leak");
  }

  @Test
  void dependencyUnavailable_returns503_safeMessage_noUpstreamBody() {
    DependencyUnavailableException ex =
        new DependencyUnavailableException(
            "unused", new RuntimeException("401 Unauthorized: \"admin-secret-leak\""));

    ResponseEntity<WrappedResponse<Void>> response = handler.onDependencyUnavailable(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.SERVICE_UNAVAILABLE);
    ApiError error = response.getBody().errors().get(0);
    assertThat(error.code()).isEqualTo("DEPENDENCY_UNAVAILABLE");
    assertThat(error.message())
        .isEqualTo("A required service is temporarily unavailable. Please try again.");
    // The upstream cause's message must never surface on the wire (privacy: root CLAUDE.md §0.6).
    assertThat(error.message()).doesNotContain("admin-secret-leak");
  }

  @Test
  void databaseOutage_returns503_likeAnyDependency(CapturedOutput output) {
    var outage =
        new CannotCreateTransactionException(
            "connection to db:5432 refused", new SQLException("refused", "08001"));

    ResponseEntity<WrappedResponse<Void>> response = handler.onUnexpected(outage, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.SERVICE_UNAVAILABLE);
    assertThat(output.getAll())
        .contains("CannotCreateTransactionException, SQLState 08001")
        .doesNotContain("refused");
    assertThat(response.getBody().errors())
        .isEqualTo(
            handler
                .onDependencyUnavailable(
                    new DependencyUnavailableException("unused", null), request)
                .getBody()
                .errors());
  }

  @Test
  void upstreamRejected_returns502_safeMessage_noUpstreamBody() {
    UpstreamRejectedException ex =
        new UpstreamRejectedException(
            "unused", new RuntimeException("400 Bad Request: \"handle=bob@example.com\""));

    ResponseEntity<WrappedResponse<Void>> response = handler.onUpstreamRejected(ex, request);

    assertThat(response.getStatusCode()).isEqualTo(HttpStatus.BAD_GATEWAY);
    ApiError error = response.getBody().errors().get(0);
    assertThat(error.code()).isEqualTo("UPSTREAM_REJECTED");
    assertThat(error.message()).isEqualTo("A required service could not process the request.");
    // Neither the handle nor the upstream body may surface on the wire (privacy: root CLAUDE.md
    // §0.6).
    assertThat(error.message()).doesNotContain("bob");
    assertThat(error.message()).doesNotContain("@");
  }
}
