#!/usr/bin/env python3
# Build the small ONNX fixtures used by test_npu_stack.sh.
import os
import numpy as np, onnx
from onnx import helper, TensorProto, numpy_helper

F = TensorProto.FLOAT
OUT = '/home/radxa/npu-compute/testdata'
os.makedirs(OUT, exist_ok=True)

# save a one-input graph and its input tensor
def save(name, nodes, inits, ishape, oshape, x):
    graph = helper.make_graph(nodes, name,
        [helper.make_tensor_value_info('input', F, list(ishape))],
        [helper.make_tensor_value_info('out', F, list(oshape))], inits)
    model = helper.make_model(graph, opset_imports=[helper.make_operatorsetid('', 12)])
    model.ir_version = 7
    onnx.checker.check_model(model)
    onnx.save(model, OUT + '/' + name + '.onnx')
    np.save(OUT + '/' + name + '_x.npy', x)

# cached matmul plus a ReLU
def matmul():
    B = np.load('/home/radxa/npu-compute/matmul64_B.npy').astype(np.float32)
    x = np.random.RandomState(7).uniform(-.5, .5, (1024, 64)).astype(np.float32)
    nodes = [helper.make_node('MatMul', ['input', 'B'], ['mm']),
             helper.make_node('Relu', ['mm'], ['out'])]
    save('graph64', nodes, [numpy_helper.from_array(B, 'B')], (1024, 64), (1024, 64), x)

# 4->8 3x3 conv (compiled and cached on first run)
def conv():
    w = np.random.RandomState(8).uniform(-.2, .2, (8, 4, 3, 3)).astype(np.float32)
    b = np.zeros(8, np.float32)
    x = np.random.RandomState(9).uniform(-.5, .5, (1, 4, 32, 32)).astype(np.float32)
    nodes = [helper.make_node('Conv', ['input', 'W', 'B'], ['out'], kernel_shape=[3, 3], pads=[1, 1, 1, 1])]
    save('graph_conv2', nodes, [numpy_helper.from_array(w, 'W'), numpy_helper.from_array(b, 'B')],
         (1, 4, 32, 32), (1, 8, 32, 32), x)

# max pool 2x2
def pool():
    x = np.random.RandomState(10).uniform(-.5, .5, (1, 64, 32, 32)).astype(np.float32)
    nodes = [helper.make_node('MaxPool', ['input'], ['out'], kernel_shape=[2, 2], strides=[2, 2])]
    save('graph_pool', nodes, [], (1, 64, 32, 32), (1, 64, 16, 16), x)

# FIR filterbank in conv form
def fir():
    w = np.random.RandomState(11).uniform(-.2, .2, (16, 8, 1, 16)).astype(np.float32)
    x = np.random.RandomState(12).uniform(-1, 1, (1, 8, 1, 1024)).astype(np.float32)
    nodes = [helper.make_node('Conv', ['input', 'W'], ['out'], kernel_shape=[1, 16], pads=[0, 0, 0, 15])]
    save('graph_fir', nodes, [numpy_helper.from_array(w, 'W')],
         (1, 8, 1, 1024), (1, 16, 1, 1024), x)

# large reduction
def reduce():
    x = np.random.RandomState(13).uniform(-1, 1, (256, 64, 64)).astype(np.float32)
    nodes = [helper.make_node('ReduceSum', ['input'], ['out'], axes=[0], keepdims=0)]
    save('graph_reduce', nodes, [], (256, 64, 64), (64, 64), x)

if __name__ == '__main__':
    matmul(); conv(); pool(); fir(); reduce()
    print('wrote', len(os.listdir(OUT)), 'fixture files to', OUT)
