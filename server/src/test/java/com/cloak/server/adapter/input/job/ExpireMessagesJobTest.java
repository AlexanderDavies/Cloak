package com.cloak.server.adapter.input.job;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import com.cloak.server.usecase.ExpireMessagesUseCase;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;

@ExtendWith(OutputCaptureExtension.class)
class ExpireMessagesJobTest {

  private final ExpireMessagesUseCase useCase = mock(ExpireMessagesUseCase.class);
  private final ExpireMessagesJob job = new ExpireMessagesJob(useCase);

  @Test
  void exception_isLoggedByClassOnly(CapturedOutput output) {
    when(useCase.expireAll()).thenThrow(new IllegalStateException("names-a-person"));

    assertThatCode(job::run).doesNotThrowAnyException();

    assertThat(output.getAll())
        .contains("java.lang.IllegalStateException")
        .doesNotContain("names-a-person");
  }
}
