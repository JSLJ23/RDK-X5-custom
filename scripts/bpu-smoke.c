#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <hb_dnn.h>

enum { WIDTH = 224, HEIGHT = 224, Y_SIZE = WIDTH * HEIGHT, FRAME_SIZE = Y_SIZE * 3 / 2 };
enum { IMAGE_NET_CLASSES = 1000, EXPECTED_CLASS = 24 };

static bool checked(int result, const char *operation)
{
    if (result != 0) {
        fprintf(stderr, "%s failed (%d)\n", operation, result);
    }
    return result == 0;
}

static bool load_plane(hbSysMem *memory, FILE *frame, unsigned bytes, unsigned buffer_size)
{
    if (buffer_size < bytes || buffer_size > 8 * FRAME_SIZE) {
        fprintf(stderr, "Unexpected input plane size\n");
        return false;
    }
    if (!checked(hbSysAllocCachedMem(memory, buffer_size), "allocate input memory")) {
        return false;
    }
    memset(memory->virAddr, 0, buffer_size);
    if (fread(memory->virAddr, 1, bytes, frame) != bytes) {
        fprintf(stderr, "Input image is shorter than one NV12 frame\n");
        return false;
    }
    return checked(hbSysFlushMem(memory, HB_SYS_MEM_CACHE_CLEAN), "flush input memory");
}

static bool read_top_class(const hbDNNTensor *output, int *top_class)
{
    const hbDNNTensorProperties *properties = &output->properties;
    const hbSysMem *memory = &output->sysMem[0];
    size_t count = 1;
    for (int i = 0; i < properties->validShape.numDimensions; ++i) {
        if (i >= HB_DNN_TENSOR_MAX_DIMENSIONS) {
            return false;
        }
        int dimension = properties->validShape.dimensionSize[i];
        if (dimension < 1 || (size_t)dimension > IMAGE_NET_CLASSES / count) {
            return false;
        }
        count *= (size_t)dimension;
    }
    if (count != IMAGE_NET_CLASSES || memory->memSize < count * sizeof(float)) {
        return false;
    }

    float maximum = -INFINITY;
    for (size_t index = 0; index < count; ++index) {
        float score;
        if (properties->tensorType == HB_DNN_TENSOR_TYPE_F32) {
            score = ((const float *)memory->virAddr)[index];
        } else if (properties->tensorType == HB_DNN_TENSOR_TYPE_S32) {
            const hbDNNQuantiScale *scale = &properties->scale;
            if (properties->quantiType != SCALE ||
                (scale->scaleLen != 1 && scale->scaleLen != IMAGE_NET_CLASSES) ||
                scale->zeroPointLen != 0) {
                return false;
            }
            score = ((const int32_t *)memory->virAddr)[index] *
                    scale->scaleData[scale->scaleLen == 1 ? 0 : index];
        } else {
            return false;
        }
        if (!isfinite(score)) {
            return false;
        }
        if (score > maximum) {
            maximum = score;
            *top_class = (int)index;
        }
    }
    return true;
}

int main(int argc, char **argv)
{
    if (argc != 3) {
        fprintf(stderr, "Usage: %s MODEL INPUT_NV12\n", argv[0]);
        return EXIT_FAILURE;
    }

    FILE *frame = fopen(argv[2], "rb");
    if (!frame) {
        perror(argv[2]);
        return EXIT_FAILURE;
    }

    hbPackedDNNHandle_t packed = NULL;
    hbDNNHandle_t model = NULL;
    hbDNNTaskHandle_t task = NULL;
    hbDNNTensor input = {0};
    hbDNNTensor output = {0};
    hbDNNTensor *outputs = &output;
    const char *filename = argv[1];
    const char **names = NULL;
    int32_t models = 0, inputs = 0, output_count = 0;
    int result = EXIT_FAILURE;
    int top_class = -1;

    if (!checked(hbDNNInitializeFromFiles(&packed, &filename, 1), "initialize model") ||
        !checked(hbDNNGetModelNameList(&names, &models, packed), "list models") ||
        models != 1 ||
        !checked(hbDNNGetModelHandle(&model, packed, names[0]), "select model") ||
        !checked(hbDNNGetInputCount(&inputs, model), "count inputs") ||
        !checked(hbDNNGetOutputCount(&output_count, model), "count outputs") ||
        inputs != 1 || output_count != 1 ||
        !checked(hbDNNGetInputTensorProperties(&input.properties, model, 0), "get input") ||
        !checked(hbDNNGetOutputTensorProperties(&output.properties, model, 0), "get output")) {
        goto cleanup;
    }

    if (input.properties.tensorType == HB_DNN_IMG_TYPE_NV12) {
        if (!load_plane(&input.sysMem[0], frame, FRAME_SIZE, input.properties.alignedByteSize)) {
            goto cleanup;
        }
    } else if (input.properties.tensorType == HB_DNN_IMG_TYPE_NV12_SEPARATE) {
        if (!load_plane(&input.sysMem[0], frame, Y_SIZE, Y_SIZE) ||
            !load_plane(&input.sysMem[1], frame, Y_SIZE / 2, Y_SIZE / 2)) {
            goto cleanup;
        }
    } else {
        fprintf(stderr, "Expected NV12 input\n");
        goto cleanup;
    }
    if (fgetc(frame) != EOF || ferror(frame) || output.properties.alignedByteSize <= 0 ||
        output.properties.alignedByteSize > 1024 * 1024) {
        fprintf(stderr, "Unexpected frame length or output buffer size\n");
        goto cleanup;
    }
    if (!checked(hbSysAllocCachedMem(&output.sysMem[0], output.properties.alignedByteSize),
                 "allocate output memory")) {
        goto cleanup;
    }

    hbDNNInferCtrlParam control;
    HB_DNN_INITIALIZE_INFER_CTRL_PARAM(&control);
    if (!checked(hbDNNInfer(&task, &outputs, &input, model, &control), "submit BPU inference") ||
        !checked(hbDNNWaitTaskDone(task, 5000), "wait for BPU") ||
        !checked(hbSysFlushMem(&output.sysMem[0], HB_SYS_MEM_CACHE_INVALIDATE), "read BPU output") ||
        !read_top_class(&output, &top_class)) {
        fprintf(stderr, "BPU validation did not produce an ImageNet classification\n");
        goto cleanup;
    }

    printf("MobileNetV4 top class: %d (expected %d)\n", top_class, EXPECTED_CLASS);
    if (top_class == EXPECTED_CLASS) {
        result = EXIT_SUCCESS;
    }

cleanup:
    if (task) {
        hbDNNReleaseTask(task);
    }
    if (output.sysMem[0].virAddr) {
        hbSysFreeMem(&output.sysMem[0]);
    }
    if (input.sysMem[1].virAddr) {
        hbSysFreeMem(&input.sysMem[1]);
    }
    if (input.sysMem[0].virAddr) {
        hbSysFreeMem(&input.sysMem[0]);
    }
    if (packed) {
        hbDNNRelease(packed);
    }
    fclose(frame);
    return result;
}
